// Simulator lifecycle through `xcrun simctl`. Needs no TCC grants.
import Foundation
import UnderstudyCore

public final class IOSSimulatorProvider: DeviceProvider {
  /// .app to reinstall when a launch asks for a state reset.
  public let appPath: String?
  /// Asked before the test helper (a child process) is built or started; throwing means that it may not be.
  private let allowHelper: @Sendable () throws -> Void
  public init(appPath: String? = nil, allowHelper: @escaping @Sendable () throws -> Void = {}) {
    self.appPath = appPath; self.allowHelper = allowHelper
  }

  public enum HelperState: Sendable { case ready, notBuilt, missing }
  public static func helperState() async -> HelperState {
    switch await IOSTestHelper.isBuilt() { case true?: return .ready; case false?: return .notBuilt; case nil: return .missing }
  }

  /// Builds the helper if this Xcode has none yet. The device names the kind of build; it doesn't have to run.
  public static func buildHelper(for udid: String) async throws { try await IOSTestHelper(udid: udid, allow: {}).prepare() }

  /// Before another process uses the simulators: ends this process's helpers. The next launch of an app starts one again.
  public static func releaseHelpers() async { await IOSTestHelper.releaseAll() }

  struct SimDevice { var info: DeviceInfo; var deviceType: String }

  static func simulators() async throws -> [SimDevice] {
    let out = try await Shell.check(["xcrun", "simctl", "list", "-j", "devices"])
    guard let root = try JSONSerialization.jsonObject(with: out.stdout) as? [String: Any],
          let byRuntime = root["devices"] as? [String: [[String: Any]]] else {
      throw UnderstudyError("simctl.parse", "unexpected `simctl list -j devices` output")
    }
    return byRuntime.sorted { $0.key > $1.key }.flatMap { runtime, devices -> [SimDevice] in
      // com.apple.CoreSimulator.SimRuntime.iOS-27-3
      let tail = runtime.components(separatedBy: "SimRuntime.").last ?? runtime
      guard tail.hasPrefix("iOS-") else { return [] }
      let version = tail.dropFirst(4).replacingOccurrences(of: "-", with: ".")
      return devices.compactMap { d in
        guard let udid = d["udid"] as? String, let name = d["name"] as? String, d["isAvailable"] as? Bool != false else { return nil }
        return SimDevice(info: DeviceInfo(id: udid, name: name, platform: .ios, osVersion: version,
                                          state: (d["state"] as? String ?? "unknown").lowercased()),
                         deviceType: d["deviceTypeIdentifier"] as? String ?? "")
      }
    }
  }

  public func listDevices() async throws -> [DeviceInfo] { try await Self.simulators().map(\.info) }

  public func driver(for deviceId: String) async throws -> DeviceDriver {
    guard let sim = try await Self.simulators().first(where: { $0.info.id == deviceId || $0.info.name == deviceId }) else {
      throw UnderstudyError("device.notFound", "no iOS simulator with id or name \(deviceId)")
    }
    var info = sim.info
    if info.state != "booted" { try await boot(info.id); info.state = "booted" }
    let size = try await Self.screenSize(deviceType: sim.deviceType)
    let driver = XCTestDriver(info: info, portraitSize: size, appPath: appPath, allowHelper: allowHelper)
    try await driver.start()
    return driver
  }

  public func boot(_ udid: String) async throws {
    // bootstatus -b boots when needed and returns once the device is usable.
    try await Shell.check(["xcrun", "simctl", "bootstatus", udid, "-b"], timeout: 240)
  }

  public func install(_ udid: String, appPath: String) async throws {
    try await Shell.check(["xcrun", "simctl", "install", udid, appPath])
  }

  /// Device size in points from the device type's own profile, so nothing is hard-coded per model.
  static func screenSize(deviceType: String) async throws -> Point {
    let out = try await Shell.check(["xcrun", "simctl", "list", "-j", "devicetypes"])
    guard let root = try JSONSerialization.jsonObject(with: out.stdout) as? [String: Any],
          let types = root["devicetypes"] as? [[String: Any]],
          let bundle = types.first(where: { $0["identifier"] as? String == deviceType })?["bundlePath"] as? String,
          let (w, h, s) = screenPixels(bundle: bundle), s > 0 else {
      throw UnderstudyError("device.profile", "cannot read the screen size of \(deviceType)")
    }
    return Point(x: w / s, y: h / s)
  }

  /// capabilities.plist (current device types) or the mainScreen* keys of profile.plist (older ones).
  private static func screenPixels(bundle: String) -> (Double, Double, Double)? {
    func plist(_ name: String) -> Any? {
      FileManager.default.contents(atPath: "\(bundle)/Contents/Resources/\(name).plist")
        .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) }
    }
    func triple(_ any: Any?, _ w: String, _ h: String, _ s: String) -> (Double, Double, Double)? {
      guard let d = any as? [String: Any] else { return nil }
      if let w = d[w] as? NSNumber, let h = d[h] as? NSNumber, let s = d[s] as? NSNumber { return (w.doubleValue, h.doubleValue, s.doubleValue) }
      for v in d.values { if let t = triple(v, w, h, s) { return t } }
      return nil
    }
    return triple(plist("capabilities"), "main-screen-width", "main-screen-height", "main-screen-scale")
      ?? triple(plist("profile"), "mainScreenWidth", "mainScreenHeight", "mainScreenScale")
  }
}
