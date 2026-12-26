// What an app stored on the device, read and never written: for checks that look inside the app.
// iOS: the app's data container on the simulator. Android: `run-as`, which only works for a debuggable build.
import Foundation
import UnderstudyCore

public enum AppData {
  public static let largestFile = 1024 * 1024

  /// A path inside the app's own folder.
  static func inside(_ path: String) throws -> String {
    let parts = path.split(separator: "/").map(String.init)
    guard !parts.isEmpty, !path.hasPrefix("/"), !parts.contains(".."), !path.contains("\0") else {
      throw UnderstudyError("app-data", "\"\(path)\" is not a path inside the app's own folder, such as Documents/notes.json")
    }
    return parts.joined(separator: "/")
  }

  static func container(_ appId: String, _ udid: String) async throws -> URL {
    let r = try await Shell.run(["xcrun", "simctl", "get_app_container", udid, appId, "data"], timeout: 20)
    let p = r.text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard r.status == 0, p.hasPrefix("/") else { throw UnderstudyError("app-data", "the app's data folder was not found: is \(appId) installed on this simulator?") }
    return URL(fileURLWithPath: p)
  }

  /// Copies files of the app to `folder`, keeping their names. Files that don't exist are left out.
  static func copy(_ paths: [String], of appId: String, on device: DeviceInfo, to folder: URL) async throws -> [URL] {
    var out: [URL] = []
    if device.platform == .ios {
      let root = try await container(appId, device.id).resolvingSymlinksInPath()
      for p in paths {
        let from = root.appendingPathComponent(p).resolvingSymlinksInPath()
        guard from.path.hasPrefix(root.path + "/") else { throw UnderstudyError("app-data", "\"\(p)\" leads out of the app's folder") }
        guard FileManager.default.fileExists(atPath: from.path) else { continue }
        let to = folder.appendingPathComponent((p as NSString).lastPathComponent)
        try FileManager.default.copyItem(at: from, to: to)
        out.append(to)
      }
      return out
    }
    guard let adb = AndroidADBProvider.adbPath else { throw UnderstudyError("app-data", "adb was not found") }
    for p in paths {
      let r = try await Shell.run([adb, "-s", device.id, "shell", "-T", "run-as \(AndroidADBDriver.quoted(appId)) cat \(AndroidADBDriver.quoted(p))"], timeout: 30)
      if r.status != 0 { continue }
      let to = folder.appendingPathComponent((p as NSString).lastPathComponent)
      try r.stdout.write(to: to)
      out.append(to)
    }
    if out.isEmpty {
      let probe = try await Shell.run([adb, "-s", device.id, "shell", "run-as \(AndroidADBDriver.quoted(appId)) id 2>&1"], timeout: 15).text
      if !probe.contains("uid=") { throw UnderstudyError("app-data", "Android does not let anyone read this app's data: it needs a debuggable build (\(probe.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)))") }
    }
    return out
  }

  static func scratch<T>(_ body: (URL) async throws -> T) async throws -> T {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("app-data-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    return try await body(dir)
  }

  /// Nil when there is no such file.
  public static func file(_ path: String, of appId: String, on device: DeviceInfo) async throws -> Data? {
    let p = try inside(path)
    return try await scratch { dir in
      guard let f = try await copy([p], of: appId, on: device, to: dir).first else { return nil }
      let size = try f.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
      guard size <= largestFile else { throw UnderstudyError("app-data", "\(p) has \(size) bytes; at most \(largestFile) are read") }
      return try Data(contentsOf: f)
    }
  }

  /// Rows of a query on a copy of the app's SQLite file, so the app's own is never touched or locked.
  public static func rows(_ query: String, in path: String, of appId: String, on device: DeviceInfo) async throws -> [[String: Any]]? {
    let p = try inside(path)
    guard query.range(of: #"^\s*(select|with|pragma table_info)\b"#, options: [.regularExpression, .caseInsensitive]) != nil else {
      throw UnderstudyError("app-data", "only a SELECT can be asked of the app's database")
    }
    return try await scratch { dir in
      let files = try await copy([p, p + "-wal"], of: appId, on: device, to: dir)
      guard let db = files.first(where: { $0.lastPathComponent == (p as NSString).lastPathComponent }) else { return nil }
      let r = try await Shell.run(["/usr/bin/sqlite3", "-safe", "-json", db.path, query], timeout: 20)
      guard r.status == 0 else { throw UnderstudyError("app-data", "the query failed: \(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))") }
      return r.stdout.isEmpty ? [] : (try JSONSerialization.jsonObject(with: r.stdout) as? [[String: Any]] ?? [])
    }
  }

  /// UserDefaults on iOS, a shared-preferences file on Android (`file`, default `<package>_preferences`). Nil when it is not set.
  public static func preference(_ key: String, file: String?, of appId: String, on device: DeviceInfo) async throws -> Any? {
    if device.platform == .ios {
      guard let d = try await self.file("Library/Preferences/\(file ?? appId).plist", of: appId, on: device) else { return nil }
      return ((try? PropertyListSerialization.propertyList(from: d, format: nil)) as? [String: Any])?[key]
    }
    guard let d = try await self.file("shared_prefs/\(file ?? appId + "_preferences").xml", of: appId, on: device),
          let root = try XMLDocument(data: d).rootElement() else { return nil }
    guard let e = root.children?.compactMap({ $0 as? XMLElement }).first(where: { $0.attribute(forName: "name")?.stringValue == key }) else { return nil }
    let v = e.attribute(forName: "value")?.stringValue ?? e.stringValue ?? ""
    switch e.name {
    case "boolean": return v == "true"
    case "int", "long": return Int(v) ?? v
    case "float": return Double(v) ?? v
    case "set": return e.elements(forName: "string").compactMap(\.stringValue)
    default: return v
    }
  }

  /// Makes a port of this Mac reachable from the device under the same number. The simulator shares the Mac's network.
  public static func reachPort(_ port: UInt16, from device: DeviceInfo) async throws {
    guard device.platform == .android, let adb = AndroidADBProvider.adbPath else { return }
    try await Shell.check([adb, "-s", device.id, "reverse", "tcp:\(port)", "tcp:\(port)"], timeout: 15)
  }
  public static func leavePort(_ port: UInt16, from device: DeviceInfo) async {
    guard device.platform == .android, let adb = AndroidADBProvider.adbPath else { return }
    _ = try? await Shell.run([adb, "-s", device.id, "reverse", "--remove", "tcp:\(port)"], timeout: 15)
  }
}
