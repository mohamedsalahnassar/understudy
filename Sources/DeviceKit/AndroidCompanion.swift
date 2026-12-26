// The on-device companion (an AccessibilityService, see companion/android/README.md): install, enable, reach it over
// `adb forward`, and talk to it. Everything here is optional: when the companion does not answer, AndroidADBDriver keeps
// using `uiautomator dump` and `input`, unchanged.
import Darwin
import Foundation
import UnderstudyCore

public enum AndroidCompanion {
  /// Protocol and behaviour version; must equal `VERSION` in companion/android/build.sh. The host reinstalls an older one.
  public static let version = 3

  /// "<bundleIdentifier>.companion" with '-' turned into '_' (Android package names have no hyphens). Never hard-codes the product.
  public static var packageId: String { packageId(bundleIdentifier: Brand.bundleIdentifier) }
  static func packageId(bundleIdentifier: String) -> String { bundleIdentifier.replacingOccurrences(of: "-", with: "_") + ".companion" }
  static var serviceComponent: String { packageId + "/companion.TreeService" }

  /// Environment variables carry the brand's prefix, like the engine's ("UNDERSTUDY_" today).
  public static func envName(_ suffix: String) -> String {
    String(Brand.cliName.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }) + "_" + suffix
  }

  /// `<PREFIX>_ANDROID_COMPANION=off` (or 0/false/no) keeps the uiautomator path even when the companion is installed.
  static func isDisabled(_ env: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
    ["off", "0", "false", "no"].contains((env[envName("ANDROID_COMPANION")] ?? "").lowercased())
  }

  /// `<PREFIX>_COMPANION_APK`, the app bundle's resources, or the build folder of a checkout (looked up from the working
  /// directory and the executable upwards).
  public static func apkPath() -> String? {
    let fm = FileManager.default
    var candidates: [String] = []
    if let p = ProcessInfo.processInfo.environment[envName("COMPANION_APK")] { candidates.append(p) }
    if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent("companion.apk").path) }
    for start in [fm.currentDirectoryPath, Bundle.main.executableURL?.deletingLastPathComponent().path].compactMap({ $0 }) {
      var dir = URL(fileURLWithPath: start)
      for _ in 0..<8 {
        candidates.append(dir.appendingPathComponent("companion/android/build/companion.apk").path)
        dir.deleteLastPathComponent()
      }
    }
    return candidates.first { fm.isReadableFile(atPath: $0) }
  }

  public enum State: Equatable, Sendable, CustomStringConvertible {
    case disabledByEnvironment, notInstalled(apkAvailable: Bool), notEnabled, notAnswering, outdated(Int), ready(Int)
    public var isReady: Bool { if case .ready = self { return true }; return false }
    public var description: String {
      switch self {
      case .disabledByEnvironment: return "turned off by \(envName("ANDROID_COMPANION")); using uiautomator"
      case .notInstalled(let apk): return apk ? "not installed; the first run on this device installs it" : "not installed, and no companion.apk was found (run companion/android/build.sh); using uiautomator"
      case .notEnabled: return "installed but the accessibility service is off; the next run turns it on"
      case .notAnswering: return "enabled but not answering; using uiautomator"
      case .outdated(let v): return "version \(v), expected \(version); the next run reinstalls it"
      case .ready(let v): return "ready, version \(v)"
      }
    }
  }

  /// Looks only; installs nothing.
  public static func status(adb: String, serial: String) async -> State {
    if isDisabled() { return .disabledByEnvironment }
    if let c = await connect(adb: adb, serial: serial) {
      defer { c.close() }
      if let r = try? await c.request(["op": "ping"]), r["ok"] as? Bool == true {
        let v = r["version"] as? Int ?? 0
        return v == version ? .ready(v) : .outdated(v)
      }
    }
    let path = (try? await Shell.run([adb, "-s", serial, "shell", "pm path \(packageId)"], timeout: 20).text) ?? ""
    guard path.contains("package:") else { return .notInstalled(apkAvailable: apkPath() != nil) }
    return (try? await enabledServices(adb: adb, serial: serial))?.contains(serviceComponent) == true ? .notAnswering : .notEnabled
  }

  /// A connected client, installing and enabling the companion first when that is possible. nil: use uiautomator.
  /// Physical devices only get here when named with `--device` (a run never picks one by itself).
  static func attach(adb: String, serial: String) async -> CompanionClient? {
    guard !isDisabled() else { return nil }
    if let c = await answering(adb: adb, serial: serial) { return c }
    guard let apk = apkPath() else { return nil }
    do {
      let installed = try await Shell.run([adb, "-s", serial, "shell", "pm path \(packageId)"], timeout: 20).text.contains("package:")
      var needsInstall = !installed
      if installed, let v = try await installedVersion(adb: adb, serial: serial) { needsInstall = v != version }
      if needsInstall {
        // A companion signed with another debug key cannot be updated in place; it is ours, so it is replaced.
        let r = try await Shell.run([adb, "-s", serial, "install", "-r", apk], timeout: 120)
        if r.status != 0 || !r.text.contains("Success") {
          _ = try await Shell.run([adb, "-s", serial, "uninstall", packageId], timeout: 60)
          try await Shell.check([adb, "-s", serial, "install", apk], timeout: 120)
        }
      }
      try await enable(adb: adb, serial: serial)
      for _ in 0..<40 {  // the system binds the service a moment after the setting changes
        if let c = await answering(adb: adb, serial: serial) { return c }
        try await Task.sleep(nanoseconds: 250_000_000)
      }
    } catch {}
    return nil
  }

  /// Ends the service's process; `attach` enables and starts it again.
  static func stop(adb: String, serial: String) async {
    _ = try? await Shell.run([adb, "-s", serial, "shell", "am force-stop \(packageId)"], timeout: 20)
    try? await Task.sleep(nanoseconds: 1_000_000_000)
  }

  private static func answering(adb: String, serial: String) async -> CompanionClient? {
    guard let c = await connect(adb: adb, serial: serial) else { return nil }
    if let r = try? await c.request(["op": "ping"]), r["ok"] as? Bool == true, r["version"] as? Int == version { return c }
    c.close()
    return nil
  }

  static func installedVersion(adb: String, serial: String) async throws -> Int? {
    let out = try await Shell.run([adb, "-s", serial, "shell", "dumpsys package \(packageId) | grep versionName"], timeout: 20).text
    return out.components(separatedBy: "versionName=").dropFirst().first.flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
  }

  static func enabledServices(adb: String, serial: String) async throws -> [String] {
    let out = try await Shell.run([adb, "-s", serial, "shell", "settings get secure enabled_accessibility_services"], timeout: 20).text
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return out == "null" || out.isEmpty ? [] : out.split(separator: ":").map(String.init)
  }

  /// Adds the service to the enabled list (other accessibility services are kept) and turns accessibility on.
  static func enable(adb: String, serial: String) async throws {
    var list = try await enabledServices(adb: adb, serial: serial)
    if !list.contains(serviceComponent) { list.append(serviceComponent) }
    try await Shell.check([adb, "-s", serial, "shell",
                           "settings put secure enabled_accessibility_services \(list.joined(separator: ":")); settings put secure accessibility_enabled 1"], timeout: 20)
  }

  /// Removes the service from the enabled list again (the package stays installed).
  public static func disable(adb: String, serial: String) async throws {
    let list = try await enabledServices(adb: adb, serial: serial).filter { $0 != serviceComponent }
    try await Shell.check([adb, "-s", serial, "shell",
                           "settings put secure enabled_accessibility_services \(list.isEmpty ? "\"\"" : list.joined(separator: ":"))"], timeout: 20)
  }

  /// Finds or creates the `adb forward` to the companion's socket and connects.
  static func connect(adb: String, serial: String) async -> CompanionClient? {
    let name = "localabstract:" + packageId
    guard let listed = try? await Shell.run([adb, "forward", "--list"], timeout: 20).text else { return nil }
    var port = listed.split(separator: "\n").compactMap { line -> Int? in
      let f = line.split(separator: " ").map(String.init)
      guard f.count == 3, f[0] == serial, f[2] == name, f[1].hasPrefix("tcp:") else { return nil }
      return Int(f[1].dropFirst(4))
    }.first
    if port == nil, let r = try? await Shell.run([adb, "-s", serial, "forward", "tcp:0", name], timeout: 20), r.status == 0 {
      port = Int(r.text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    guard let port else { return nil }
    return try? CompanionClient(port: port)
  }
}

/// One TCP connection to the forwarded socket; requests are serialised.
final class CompanionClient: @unchecked Sendable {
  private let lock = NSLock()
  private var fd: Int32

  init(port: Int) throws {
    fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw UnderstudyError("android.companion", "no socket") }
    var addr = sockaddr_in()
    addr.sin_family = sa_family_t(AF_INET); addr.sin_port = in_port_t(port).bigEndian; addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    let ok = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    guard ok == 0 else {
      // deinit runs for a throwing init here: forget the descriptor, or it is closed twice and the second close can hit
      // a socket somebody else just opened with the same number.
      Darwin.close(fd); fd = -1
      throw UnderstudyError("android.companion", "cannot reach the companion on port \(port)")
    }
    var one: Int32 = 1
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
    // A companion that hung up must be a thrown error, not a SIGPIPE that ends the whole process.
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    var timeout = timeval(tv_sec: 10, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
  }

  func close() { lock.withLock { if fd >= 0 { Darwin.close(fd); fd = -1 } } }
  deinit { if fd >= 0 { Darwin.close(fd) } }

  /// One request line, one reply line. `adb forward` accepts the connection even when nothing listens behind it, so an
  /// empty reply means the companion is not there.
  func request(_ message: [String: Any]) async throws -> [String: Any] {
    try await withCheckedThrowingContinuation { cont in
      DispatchQueue.global(qos: .userInitiated).async { cont.resume(with: Result { try self.requestSync(message) }) }
    }
  }

  private func requestSync(_ message: [String: Any]) throws -> [String: Any] {
    try lock.withLock {
      guard fd >= 0 else { throw UnderstudyError("android.companion", "the companion connection is closed") }
      var line = try JSONSerialization.data(withJSONObject: message)
      line.append(10)
      var sent = 0
      try line.withUnsafeBytes { raw in
        while sent < line.count {
          let n = Darwin.send(fd, raw.baseAddress! + sent, line.count - sent, 0)
          guard n > 0 else { throw UnderstudyError("android.companion", "the companion connection broke") }
          sent += n
        }
      }
      var reply = Data(), chunk = [UInt8](repeating: 0, count: 65536)
      while reply.last != 10 {
        let n = Darwin.recv(fd, &chunk, chunk.count, 0)
        guard n > 0 else { throw UnderstudyError("android.companion", n == 0 ? "the companion is not answering" : "the companion timed out") }
        reply.append(contentsOf: chunk[0..<n])
      }
      guard let json = try JSONSerialization.jsonObject(with: reply) as? [String: Any] else { throw UnderstudyError("android.companion", "unreadable reply") }
      return json
    }
  }
}
