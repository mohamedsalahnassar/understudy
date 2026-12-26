// The only file that names concrete types from the other kits.
import DeviceKit
import Foundation
import GovernanceKit
import ModelKit
import ReportKit
import UnderstudyCore

public enum Factory {
  public static var usesSimulatedDevice: Bool { EngineEnv.value("FAKE_DEVICE") == "1" }

  /// Set <PREFIX>APP_UNDER_TEST to the .app to reinstall when a playbook asks for `reset`.
  public static func deviceProvider(for platform: Platform = .ios) throws -> DeviceProvider {
    if usesSimulatedDevice { return SimulatedDeviceProvider() }
    switch platform {
    case .ios:
      return IOSSimulatorProvider(appPath: EngineEnv.value("APP_UNDER_TEST"),
                                  allowHelper: { try Egress.require(.process, PolicyEgressGate.testHelper, component: "DeviceKit.IOSTestHelper") })
    case .android: return AndroidADBProvider(apkPath: EngineEnv.value("APP_UNDER_TEST"))
    }
  }

  /// What the device layer wants said in the output of the run that is ending (the iOS test helper could not be had).
  static func deviceWarnings() -> [String] { DeviceWarnings.take() }

  /// Where adb is, or nil when the Android SDK isn't installed. Android is optional.
  public static var adbPath: String? { AndroidADBProvider.adbPath }

  /// iOS simulators, then Android devices and emulators when adb is installed. A platform that can't be listed is
  /// reported in `problems` and doesn't hide the other one.
  public static func listDevices() async -> (devices: [DeviceInfo], problems: [(platform: Platform, message: String)]) {
    var devices: [DeviceInfo] = [], problems: [(platform: Platform, message: String)] = []
    let platforms: [Platform] = usesSimulatedDevice || adbPath == nil ? [.ios] : [.ios, .android]
    for platform in platforms {
      do { devices += try await deviceProvider(for: platform).listDevices() } catch { problems.append((platform, "\(error)")) }
    }
    return (devices, problems)
  }

  /// Why `reset` can't wipe the app's data in this setup; nil when it can. On Android it always can (`pm clear`).
  static func resetLimitation(for platform: Platform) -> String? {
    guard platform == .ios, !usesSimulatedDevice, EngineEnv.value("APP_UNDER_TEST") == nil else { return nil }
    return "`reset` restarts the app but keeps its stored data; set \(EngineEnv.name("APP_UNDER_TEST")) to the .app to reinstall it"
  }

  public static func lanes(for policy: ModelPolicy) throws -> Lanes {
    let heuristic = HeuristicDecider()
    // Org policy lock: cloud providers only if approved. frontier without Codex cannot run; auto falls back to local.
    var policy = policy
    if let lock = PolicyContext.lock {
      if policy == .frontier, !lock.providerApproved("codex") {
        throw UnderstudyError("org-policy", "the org policy of \(lock.policy.organisation) does not approve codex, which the frontier policy needs; use --policy local")
      }
      if policy == .auto, !lock.providerApproved("codex") { policy = .local }
    }
    switch policy {
    case .offline:
      return Lanes(heuristic: heuristic)
    case .local:
      let mlx = MLXSidecar.shared
      var lanes = Lanes(heuristic: heuristic, tree: mlx.treeDecider, vision: mlx.visionGrounder, judge: CorroboratedJudge(mlx.judge))
      lanes.explainer = mlx.judge
      lanes.warmUp = { try await mlx.warmUp() }
      return lanes
    case .frontier:
      let codex = CodexCLIProvider.shared
      return Lanes(heuristic: heuristic, tree: codex.treeDecider, vision: codex.visionGrounder, judge: frontierJudge(codex),
                   planner: codex.treeDecider)
    case .auto:
      let mlx = MLXSidecar.shared, codex = CodexCLIProvider.shared
      var lanes = Lanes(heuristic: heuristic,
                   tree: FallbackDecider(mlx.treeDecider, codex.treeDecider),
                   vision: FallbackGrounder(mlx.visionGrounder, codex.visionGrounder),
                   judge: FallbackJudge(CorroboratedJudge(mlx.judge), frontierJudge(codex)),
                   planner: codex.treeDecider)
      lanes.explainer = FallbackJudge(mlx.judge, frontierJudge(codex))
      lanes.warmUp = { try await mlx.warmUp() }
      return lanes
    }
  }

  /// Haiku when the `claude` CLI is there (it passed no false claim in our judge benchmark), with Codex behind it.
  private static func frontierJudge(_ codex: CodexCLIProvider) -> AssertionJudge {
    if let lock = PolicyContext.lock, !lock.providerApproved("claude") { return codex.judge }
    return ClaudeCLIJudge.installed().map { FallbackJudge($0, codex.judge) } ?? codex.judge
  }

  static func writeReports(_ r: RunResult, runDir: URL) throws { try ReportWriter.write(r, runDir: runDir) }
  public static func renderReports(runDir: URL) throws { try writeReports(EngineJSON.loadResult(runDir: runDir), runDir: runDir) }
}

/// Whether the name of an element has anything to do with a step.
enum NameCheck {
  static func fits(step: String, name: String) -> Bool { TargetCheck.fits(step: step, name: name) }
}

/// Whether two texts are about the same thing: a telling word or a synonym in common.
enum TargetWords {
  static func share(_ a: String, _ b: String) -> Bool { b.contains { $0.isLetter || $0.isNumber } && TargetCheck.fits(step: a, name: b) }
}

enum DeterministicCheck {
  static func run(_ a: Assertion, _ tree: UITree) -> Verdict? { DeterministicAssertions.check(a, tree: tree) }
}
