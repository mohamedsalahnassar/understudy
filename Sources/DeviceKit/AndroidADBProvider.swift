// Android devices and emulators through adb. Needs no macOS permissions.
import Foundation
import UnderstudyCore

public final class AndroidADBProvider: DeviceProvider {
  /// .apk to install when the app is missing at launch. A path that is not an .apk is ignored.
  public let apkPath: String?
  public init(apkPath: String? = nil) { self.apkPath = apkPath?.lowercased().hasSuffix(".apk") == true ? apkPath : nil }

  /// nil when adb isn't installed.
  public static var adbPath: String? { try? tool("platform-tools/adb") }

  /// The app bundle gets a bare PATH from Launch Services, so the SDK is looked up by location.
  static func tool(_ relative: String) throws -> String {
    let env = ProcessInfo.processInfo.environment
    let roots = [env["ANDROID_HOME"], env["ANDROID_SDK_ROOT"], NSHomeDirectory() + "/Library/Android/sdk"].compactMap { $0 }
    let name = (relative as NSString).lastPathComponent
    let paths = roots.map { $0 + "/" + relative } + ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + name }
    guard let hit = paths.first(where: FileManager.default.isExecutableFile) else {
      throw UnderstudyError("android.sdk", "\(name) not found; install the Android SDK or set ANDROID_HOME")
    }
    return hit
  }

  /// A phone or tablet that is ready. Only emulators are ever "booted", the state that lets a run pick a device by itself:
  /// someone's own phone is used only when it is named with `--device`.
  public static let physicalReadyState = "connected"

  /// What one `getprop` call says about a device adb calls "device".
  static func describe(serial: String, properties: Properties) -> DeviceInfo {
    let state = !properties.bootCompleted ? "booting" : isEmulator(serial: serial, properties: properties) ? "booted" : physicalReadyState
    return DeviceInfo(id: serial, name: properties.avd.isEmpty ? properties.model : properties.avd, platform: .android, osVersion: properties.release, state: state)
  }

  /// Emulators reached over TCP have an address as serial, so the kernel flag counts too. When in doubt it is a real device.
  static func isEmulator(serial: String, properties: Properties) -> Bool {
    serial.hasPrefix("emulator-") || properties.qemu == "1"
  }

  struct Properties {
    var release = "", bootCompleted = false, model = "", avd = "", qemu = ""
    /// `ro.kernel.qemu` is gone from recent Android versions; `ro.boot.qemu` replaced it.
    static let command = "for p in ro.build.version.release sys.boot_completed ro.product.model ro.boot.qemu.avd_name ro.kernel.qemu ro.boot.qemu; do getprop $p; done"
    init?(output: String) {
      let p = output.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      guard p.count >= 6 else { return nil }
      release = p[0]; bootCompleted = p[1] == "1"; model = p[2]; avd = p[3]; qemu = p[4].isEmpty ? p[5] : p[4]
    }
  }

  /// Running devices by serial, then emulators that are not running (id = AVD name, state "shutdown").
  public func listDevices() async throws -> [DeviceInfo] {
    let adb = try Self.tool("platform-tools/adb")
    var devices: [DeviceInfo] = []
    let listed = try await Shell.check([adb, "devices"], timeout: 20).text.split(separator: "\n")
    for line in listed.drop(while: { !$0.hasPrefix("List of devices") }).dropFirst() {
      let f = line.split(whereSeparator: \.isWhitespace).map(String.init)
      guard f.count >= 2, !f[0].hasPrefix("*") else { continue }
      guard f[1] == "device" else {  // offline, unauthorized
        devices.append(DeviceInfo(id: f[0], name: f[0], platform: .android, osVersion: "?", state: f[1])); continue
      }
      guard let p = Properties(output: try await Shell.run([adb, "-s", f[0], "shell", Properties.command], timeout: 20).text) else { continue }
      devices.append(Self.describe(serial: f[0], properties: p))
    }
    if let emulator = try? Self.tool("emulator/emulator"), let r = try? await Shell.run([emulator, "-list-avds"], timeout: 20) {
      let running = Set(devices.map(\.name))
      for avd in r.text.split(separator: "\n").map(String.init) where !avd.contains(" ") && !running.contains(avd) {
        devices.append(DeviceInfo(id: avd, name: avd, platform: .android, osVersion: "?", state: "shutdown"))
      }
    }
    return devices
  }

  public func driver(for deviceId: String) async throws -> DeviceDriver {
    func find() async throws -> DeviceInfo? { try await listDevices().first { $0.id == deviceId || $0.name == deviceId } }
    guard var info = try await find() else { throw UnderstudyError("device.notFound", "no Android device with id or name \(deviceId)") }
    if info.state == "shutdown" { try startEmulator(info.name) }
    let end = Clock.monoMs() + 180_000
    while info.state != "booted", info.state != Self.physicalReadyState {
      if ["unauthorized", "offline"].contains(info.state), Clock.monoMs() > end - 150_000 {
        throw UnderstudyError("device.state", "\(info.id) is \(info.state); accept the USB debugging prompt on the device or reconnect it")
      }
      guard Clock.monoMs() < end else { throw UnderstudyError("device.boot", "\(deviceId) did not finish booting in 180 s") }
      try await Task.sleep(nanoseconds: 500_000_000)
      if let now = try await find() { info = now }
    }
    return try await AndroidADBDriver(info: info, adb: Self.tool("platform-tools/adb"), apkPath: apkPath)
  }

  /// Starts an AVD that outlives this process.
  private func startEmulator(_ avd: String) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: try Self.tool("emulator/emulator"))
    p.arguments = ["-avd", avd]
    p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
    try p.run()
  }

  public func install(_ serial: String, apkPath: String) async throws {
    try await Shell.check([Self.tool("platform-tools/adb"), "-s", serial, "install", "-r", apkPath], timeout: 300)
  }
}
