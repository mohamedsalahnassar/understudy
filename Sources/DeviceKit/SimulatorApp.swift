// What is done to an app on a simulator with `simctl` and files alone, and small rules for reading its screen.
import Foundation
import UnderstudyCore

enum SimulatorApp {
  // MARK: A clean start

  /// Wipes the app's data and installs it again. Only `simctl` and files; needs no permission.
  static func reset(_ appId: String, device: String, appPath: String) async throws {
    _ = try? await Shell.run(["xcrun", "simctl", "terminate", device, appId])
    // Data an app shares with its widgets lives in app group containers, which an uninstall on a simulator leaves.
    let groupOutput = (try? await Shell.run(["xcrun", "simctl", "get_app_container", device, appId, "groups"]))?.text ?? ""
    let groups = appGroups(groupOutput, device: device)
    let data = dataContainer((try? await Shell.run(["xcrun", "simctl", "get_app_container", device, appId, "data"]))?.text ?? "", device: device)
    await clearPreferences(preferenceDomains(appId: appId, data: data, groups: groups), device: device)
    // A simulator may refuse to remove apps (a restriction on app removal), so the containers are emptied either way.
    _ = try? await Shell.run(["xcrun", "simctl", "uninstall", device, appId])
    // What was granted goes with the data. Notifications and the camera are not among what a simulator can take back.
    _ = try? await Shell.run(["xcrun", "simctl", "privacy", device, "reset", "all", appId], timeout: 30)
    for group in groups { empty(group.folder) }
    if let data { emptyData(data) }
    try await Shell.check(["xcrun", "simctl", "install", device, appPath])
  }

  /// The preference service keeps an app's values in memory and writes them back after their files are gone, so each domain
  /// of the app is cleared through it. It only notices a domain whose file exists: a marker is written first, then the whole
  /// domain deleted. Only domains inside the app's own containers are named.
  static func clearPreferences(_ domains: [URL], device: String) async {
    for domain in domains {
      try? FileManager.default.createDirectory(at: domain.deletingLastPathComponent(), withIntermediateDirectories: true)
      let defaults = ["xcrun", "simctl", "spawn", device, "defaults"]
      _ = try? await Shell.run(defaults + ["write", domain.path, "UnderstudyReset", "-bool", "true"], timeout: 20)
      _ = try? await Shell.run(defaults + ["delete", domain.path], timeout: 20)
    }
  }

  /// The preference domains of an app, as paths without ".plist": its own, one per app group (both may exist only in the
  /// preference service's memory, so they are named whether or not there is a file), and any other with a file in them.
  static func preferenceDomains(appId: String, data: URL?, groups: [AppGroup]) -> [URL] {
    var domains: [URL] = []
    func add(_ container: URL, _ name: String) {
      let folder = container.appendingPathComponent("Library/Preferences")
      let files = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        .filter { $0.hasSuffix(".plist") && !$0.hasPrefix(".") }.map { String($0.dropLast(6)) }
      for n in [name] + files.sorted() where !domains.contains(folder.appendingPathComponent(n)) { domains.append(folder.appendingPathComponent(n)) }
    }
    if let data { add(data, appId) }
    for g in groups { add(g.folder, g.name) }
    return domains
  }

  struct AppGroup: Equatable { var name: String; var folder: URL }

  /// The app group containers in `simctl get_app_container … groups` output ("group<tab>path" lines) that belong to this
  /// simulator; nothing else is ever emptied.
  static func groupContainers(_ output: String, device: String) -> [URL] { appGroups(output, device: device).map(\.folder) }
  static func appGroups(_ output: String, device: String) -> [AppGroup] {
    output.split(separator: "\n").compactMap { line in
      let parts = line.split(separator: "\t")
      guard parts.count == 2, let folder = container(String(parts[1]), device: device, kind: "Shared/AppGroup") else { return nil }
      return AppGroup(name: String(parts[0]), folder: folder)
    }
  }
  /// The data container in `simctl get_app_container … data` output, under the same limit.
  static func dataContainer(_ output: String, device: String) -> URL? {
    container(output.trimmingCharacters(in: .whitespacesAndNewlines), device: device, kind: "Data/Application")
  }
  /// A folder strictly inside this simulator's containers of one kind.
  private static func container(_ path: String, device: String, kind: String) -> URL? {
    let path = URL(fileURLWithPath: path).standardizedFileURL.path
    let marker = "/CoreSimulator/Devices/\(device)/data/Containers/\(kind)/"
    guard !device.isEmpty, let r = path.range(of: marker), r.upperBound < path.endIndex else { return nil }
    return URL(fileURLWithPath: path)
  }
  /// Removes what is in a container, not the container or the system's own record of it.
  static func empty(_ folder: URL) {
    for item in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    where !item.lastPathComponent.hasPrefix(".com.apple.") { try? FileManager.default.removeItem(at: item) }
  }
  /// Empties a data container but keeps its standard folders, which an app expects to find.
  static func emptyData(_ container: URL) {
    for name in ["Documents", "tmp"] { empty(container.appendingPathComponent(name)) }
    let library = container.appendingPathComponent("Library")
    for item in (try? FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
      if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { empty(item) }
      else if !item.lastPathComponent.hasPrefix(".com.apple.") { try? FileManager.default.removeItem(at: item) }
    }
  }

  /// The app launched last on a device, kept across processes: the CLI is a new process for every run.
  private static func frontFile(_ device: String) -> URL {
    URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("\(Brand.bundleIdentifier).front.\(device)")
  }
  static func lastFront(device: String) -> String? { try? String(contentsOf: frontFile(device), encoding: .utf8) }
  static func rememberFront(_ appId: String, device: String) { try? appId.write(to: frontFile(device), atomically: true, encoding: .utf8) }

  // MARK: Reading and typing

  /// The same control in a later read: by identifier, else by role and name; the nearest one.
  static func match(_ want: UIElement, in elements: [UIElement]) -> UIElement? {
    func distance(_ e: UIElement) -> Double { abs(e.frame.midX - want.frame.midX) + abs(e.frame.midY - want.frame.midY) }
    return elements.filter { e in
      if let id = want.identifier { return e.identifier == id }
      // Without a name only the place tells: the one that is still there.
      if want.label == nil {
        return e.role == want.role && e.label == nil && e.identifier == nil && abs(e.frame.midX - want.frame.midX) < 8 && abs(e.frame.midY - want.frame.midY) < 8
      }
      return e.role == want.role && e.label == want.label
    }.min { distance($0) < distance($1) }
  }

  /// Labels below the status bar; empty while the app has drawn nothing.
  static func contentKey(_ t: UITree) -> String {
    t.elements.filter { $0.frame.y + $0.frame.height > 60 && ($0.label ?? $0.identifier) != nil }
      .map { $0.label ?? $0.identifier ?? "" }.joined(separator: "|")
  }

  /// Where to touch a field so that the cursor goes to its end: its last corner, or further left when something lies over
  /// that. What holds the whole field is around it, and what is inside it belongs to it.
  static func freeSpot(in f: Rect, among others: [Rect]) -> Point? {
    func holds(_ a: Rect, _ b: Rect) -> Bool { a.x <= b.x + 1 && a.y <= b.y + 1 && a.x + a.width >= b.x + b.width - 1 && a.y + a.height >= b.y + b.height - 1 }
    let over = others.filter { !holds($0, f) && !holds(f, $0) }
    let y = f.y + f.height - min(8, f.height / 2), edge = min(8, f.width / 2)
    return [f.x + f.width - edge, f.midX, f.x + f.width / 4, f.x + edge].map { Point(x: $0, y: y) }.first { p in !over.contains { $0.contains(p) } }
  }

  /// The keyboard's "smart" punctuation may rewrite what was set.
  static func typed(_ s: String) -> String {
    [("\u{2019}", "'"), ("\u{2018}", "'"), ("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{2014}", "--"), ("\u{2026}", "..."), ("\u{00A0}", " ")]
      .reduce(s) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
  }
}
