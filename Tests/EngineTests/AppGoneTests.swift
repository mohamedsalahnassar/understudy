import Foundation
import PlaybookKit
import Testing
import UnderstudyCore
@testable import Engine

/// The simulated app, which goes away as soon as a control is used. The home screen can be read then, like on a real device.
final class VanishingDevice: DeviceDriver, @unchecked Sendable {
  let app = SimulatedDevice()
  private let lock = NSLock()
  private let trigger: String, how: AppAbsence, dead: Bool
  private var away: AppAbsence?, reads = 0, backAfter: Int
  private(set) var touchedHome = false
  /// `backAfter`: reads until an app in the background is back. `dead`: it stops whenever it is started.
  init(on trigger: String, _ how: AppAbsence = .notRunning, backAfter: Int = .max, dead: Bool = false) {
    self.trigger = trigger; self.how = how; self.backAfter = backAfter; self.dead = dead
  }
  var info: DeviceInfo { app.info }
  func launch(appId: String, resetState: Bool, arguments: [String]) async throws {
    if dead { throw UnderstudyError(UnderstudyError.appStopped, "\(appId) stopped while it was starting") }
    lock.withLock { away = nil }
    try await app.launch(appId: appId, resetState: resetState, arguments: arguments)
  }
  func terminate(appId: String) async throws {}
  func crashReport(_ appId: String) async -> CrashReport? { CrashReport(summary: "SIGTRAP, in checkout() with Test1234!", text: "{} Test1234!", fileExtension: "ips") }
  func screenshot() async throws -> Screenshot { try await app.screenshot() }
  func waitForSettle(quietMs: Int, timeoutMs: Int) async throws -> Double { 1 }
  func snapshot() async throws -> UITree {
    let gone: AppAbsence? = lock.withLock {
      if away != nil { reads += 1; if reads > backAfter { away = nil } }
      return away
    }
    guard let gone else { return try await app.snapshot() }
    let icons = ["Fitness", "Watch", "Demo"].enumerated().map { UIElement(ref: "e\($0 + 1)", role: "button", label: $1, frame: Rect(x: 20 + Double($0) * 90, y: 80, width: 70, height: 70)) }
    return UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: icons, capturedAtMs: 0, captureMs: 0, absence: gone)
  }
  func perform(_ action: DeviceAction, in tree: UITree?) async throws -> ActionOutcome {
    if lock.withLock({ if away != nil { touchedHome = true }; return away != nil }) { return ActionOutcome(ok: true, channel: "test", injectMs: 0) }
    let out = try await app.perform(action, in: tree)
    if case let .tapElement(ref) = action, let e = tree?.element(ref), e.identifier == trigger || e.label == trigger { lock.withLock { away = how } }
    return out
  }
}

@Suite struct AppGoneTests {
  private func run(_ d: VanishingDevice, when: [String] = ["the app is launched", "I tap \"Login\""], then: [String],
                   lanes: Lanes = Lanes(heuristic: PhraseDecider()), timing: EngineTiming = Bench.shortWindows, _ change: (inout Playbook) -> Void = { _ in }) async throws -> RunResult {
    let b = Bench()
    var p = Bench.playbook(when: when, then: then)
    change(&p)
    let r = RunRequest(playbookPath: p.path, policy: .offline, outputRoot: b.root.path, memoryRoot: b.root.path)
    return try await Runner(device: d, lanes: lanes, memory: nil, sink: nil, timing: timing).run(p, request: r)
  }
  private func failing(_ r: RunResult) -> StepResult? { r.scenarios[0].steps.first { $0.status != .passed } }

  @Test func theStepThatEndsTheAppFails() async throws {
    let r = try await run(VanishingDevice(on: "Login"), then: ["I should not see \"Something went wrong\""])
    #expect(r.status == .failed)
    let step = try #require(failing(r))
    #expect(step.index == 2 && step.deviation == .appStopped && step.change?.kind == .regression)
    #expect(step.message?.contains("stopped running") == true)
  }

  @Test func theCrashReportIsKeptWithoutSecrets() async throws {
    let b = Bench()
    b.secrets = SecretResolver(overrides: [SecretResolver.envName(for: "pw"): "Test1234!"], useKeychain: false)
    let p = Bench.playbook(when: ["the app is launched", "I tap \"Login\"", "I enter \"<pw>\" into the \"input-password\" field", "I tap \"Home\""],
                           then: ["I should see \"WEBDRIVER\""], data: ["pw": "secret:pw"])
    let r = RunRequest(playbookPath: p.path, policy: .offline, outputRoot: b.root.path, memoryRoot: b.root.path)
    let out = try await Runner(device: VanishingDevice(on: "Home"), lanes: Lanes(heuristic: PhraseDecider()), memory: nil, sink: nil, secrets: b.secrets, timing: Bench.shortWindows).run(p, request: r)
    #expect(out.scenarios[0].steps[2].text.contains("Test1234!") == false)      // the password was in use
    let step = try #require(failing(out)), path = try #require(step.crashReportPath)
    #expect(step.message?.contains("It crashed: SIGTRAP, in checkout()") == true && step.message?.contains("Test1234!") == false)
    let dir = try #require(FileManager.default.contentsOfDirectory(at: b.root, includingPropertiesForKeys: nil).first { $0.lastPathComponent.contains("wdio.login") })
    #expect(try !String(contentsOf: dir.appendingPathComponent(path), encoding: .utf8).contains("Test1234!"))
  }

  /// The app is somewhere else when the check is made. Each of these holds on a home screen, or would ask a judge about it.
  @Test(arguments: ["I should not see \"Something went wrong\"", "I should see \"Demo\"", "everything looks fine", "[fine]", "I see \"Demo\", captured as x",
                    "I scroll down until I don't see \"Something went wrong\"", "if I don't see \"Email\", I scroll down"])
  func noCheckHoldsOnAnotherScreen(_ check: String) async throws {
    let judge = StubJudge(passes: true)
    let r = try await run(VanishingDevice(on: "Login", .inBackground), then: [check], lanes: Lanes(heuristic: PhraseDecider(), judge: judge)) {
      $0.meta.assertions = ["fine": TypedAssertion(judge: "everything looks fine")]
    }
    #expect(r.status == .failed)
    #expect(failing(r)?.deviation == .appNotInFront)
    #expect(judge.seen.isEmpty)
  }

  @Test func anAdvisoryCheckDoesNotExcuseIt() async throws {
    let r = try await run(VanishingDevice(on: "Login", .inBackground), then: ["[fine]"], lanes: Lanes(heuristic: PhraseDecider(), judge: StubJudge(passes: true))) {
      $0.meta.assertions = ["fine": TypedAssertion(judge: "everything looks fine", advisory: true)]
    }
    #expect(r.status == .failed)
  }

  @Test func nothingIsTappedOnTheHomeScreen() async throws {
    let d = VanishingDevice(on: "Login", .inBackground)
    let r = try await run(d, when: ["the app is launched", "I tap \"Login\"", "I tap \"Watch\""], then: ["I should see \"Demo\""])
    #expect(failing(r)?.index == 3 && failing(r)?.deviation == .appNotInFront)
    #expect(!d.touchedHome)
  }

  @Test func anAppThatComesBackIsWaitedFor() async throws {
    var patient = Bench.shortWindows
    patient.resolveWindowMs = 20_000      // it ends as soon as the app is back; a busy Mac gets the time it needs
    let r = try await run(VanishingDevice(on: "Login", .inBackground, backAfter: 3), then: ["I should see \"Email\""], timing: patient)
    #expect(r.status == .passed)
  }

  @Test(arguments: [(AppAbsence.notRunning, "stopped running"), (.inBackground, "no longer in front")])
  func exploringSaysThatTheAppHasGone(_ how: AppAbsence, _ words: String) async throws {
    let tree = UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: [], capturedAtMs: 0, captureMs: 0, absence: how)
    let look = FrontApp(device: SimulatedDevice(), appId: "a", pace: Pace(quietMs: 0, timeoutMs: 0), progress: { _ in }, tap: { _, _, _ in })
    guard case let .away(why, _) = try await look.look(after: "\"Buy\"", .init(tree: tree)) else { Issue.record("not away"); return }
    #expect(why.contains(words))
  }

  @Test func theAppMayBeStartedAgain() async throws {
    let d = VanishingDevice(on: "Login", .inBackground)
    let r = try await run(d, when: ["the app is launched", "I tap \"Login\"", "the app is launched"], then: ["I should see \"WEBDRIVER\""])
    #expect(r.status == .passed)
    #expect(d.app.launches == 2)
  }

  @Test func anAppThatDoesNotStartIsAFailureOfTheApp() async throws {
    let r = try await run(VanishingDevice(on: "", dead: true), then: ["I should see \"WEBDRIVER\""])
    #expect(r.status == .failed)
    #expect(failing(r)?.deviation == .appStopped)
  }
}
