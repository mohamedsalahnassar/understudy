import Foundation
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct RunnerTests {
  @Test func passingRunWritesEvidenceAndReports() async throws {
    let b = Bench(), rec = Recorder()
    let r = try await b.run(Bench.playbook(), sink: rec)
    #expect(r.status == .passed, "\(r.scenarios.flatMap(\.steps).compactMap(\.message))")
    #expect(r.modelCalls == 0)
    #expect(r.memoryHits == 0)
    #expect(b.device.launches == 1, "a launch step right after the runner's own launch must not restart the app")
    let fm = FileManager.default
    for f in ["result.json", "events.jsonl", "report.html", "junit.xml", "ctrf.json", "summary.md", "steps/001.png", "steps/006.tree.json"] {
      #expect(fm.fileExists(atPath: b.dir(r).appendingPathComponent(f).path), "missing \(f)")
    }
    #expect(try EngineJSON.loadResult(runDir: b.dir(r)).status == .passed)
    let tailed = EventTail(url: b.dir(r).appendingPathComponent("events.jsonl")).poll()
    #expect(tailed.count == rec.events.count)
    guard case .runFinished(_, .passed)? = tailed.last else { Issue.record("last event is \(String(describing: tailed.last))"); return }
  }

  @Test func secondRunReplaysFromMemoryWithoutModels() async throws {
    let b = Bench()
    b.lanes.heuristic = StubbornDecider()
    // Every step needs the model the first time round.
    b.lanes.tree = StubTree { ctx in try syncPhrases(ctx) }
    b.lanes.judge = StubJudge(passes: true)      // a Then step never goes to the tree model
    let first = try await b.run(Bench.playbook())
    #expect(first.status == .passed, "\(first.scenarios.flatMap(\.steps).compactMap(\.message))")
    #expect(first.modelCalls == 6)
    let second = try await b.run(Bench.playbook()) { $0.expectZeroModelCalls = true }
    #expect(second.status == .passed, "\(second.scenarios.flatMap(\.steps).compactMap(\.message))")
    #expect(second.modelCalls == 0)
    #expect(second.memoryHits == 6)
    #expect(second.scenarios[0].steps.allSatisfy { $0.lane == .memory })
  }

  @Test func heuristicRunsAlsoFillMemory() async throws {
    let b = Bench()
    _ = try await b.run(Bench.playbook())
    let r = try await b.run(Bench.playbook())
    #expect(r.status == .passed)
    #expect(r.memoryHits == 5, "five action steps")
  }

  @Test func wrongExpectationFailsAndSkipsTheRest() async throws {
    let b = Bench()
    b.lanes.judge = StubJudge(passes: true)      // would happily say yes; it must not be asked
    let r = try await b.run(Bench.playbook(then: ["I should see \"Welcome back\"", "I tap \"OK\"", "I should not see \"Success\""]))
    #expect(r.status == .failed)
    let s = r.scenarios[0].steps
    #expect(s[5].status == .failed)
    #expect(s[5].deviation == .assertionFailed)
    #expect(s[6...].allSatisfy { $0.status == .skipped })
    #expect(r.modelCalls == 0)
    #expect(!b.device.performed.contains { if case .tapElement = $0 { return false }; if case .typeText = $0 { return false }; return true })
  }

  @Test func alertThatAnimatesInIsNotAFalseFailure() async throws {
    let b = Bench()
    var o = SimulatedDevice.Options(); o.alertDelaySnapshots = 3
    b.device = SimulatedDevice(options: o)
    b.timing.assertWindowMs = 10_000      // returns as soon as the alert shows; generous so a busy machine can't fail it
    #expect(try await b.run(Bench.playbook()).status == .passed)
  }

  @Test func missingElementIsElementNotFound() async throws {
    let b = Bench()
    let r = try await b.run(Bench.playbook(when: ["I tap \"Checkout\""]))
    #expect(r.status == .failed)
    #expect(r.scenarios[0].steps[0].deviation == .elementNotFound)
  }

  @Test func expectZeroModelCallsStopsBeforeTheModel() async throws {
    let b = Bench()
    let tree = StubTree { _ in .act([PlannedAction(kind: .tap, label: "Login")]) }
    b.lanes.tree = tree
    let r = try await b.run(Bench.playbook(when: ["open the login page"])) { $0.expectZeroModelCalls = true }
    #expect(r.status == .error)
    #expect(r.scenarios[0].steps[0].deviation == .infrastructure)
    #expect(tree.seen.isEmpty)
  }

  @Test func driverFailureIsInfrastructureAndStopsTheRun() async throws {
    let b = Bench()
    let r = try await Runner(device: BrokenDevice(), lanes: b.lanes, memory: nil, sink: nil, timing: Bench.shortWindows)
      .run(Bench.playbook(copies: 2), request: RunRequest(playbookPath: "x", outputRoot: b.root.path, memoryRoot: b.root.path))
    #expect(r.status == .error)
    #expect(r.scenarios[0].steps[0].deviation == .infrastructure)
    #expect(r.scenarios[1].status == .skipped)
  }

  @Test func failedTapIsRetriedOnceThenReported() async throws {
    let b = Bench()
    var o = SimulatedDevice.Options(); o.failingTaps = 1
    b.device = SimulatedDevice(options: o)
    #expect(try await b.run(Bench.playbook()).status == .passed)
    o.failingTaps = 2
    b.device = SimulatedDevice(options: o)
    let r = try await b.run(Bench.playbook()) { $0.useMemory = false }
    #expect(r.scenarios[0].steps[1].deviation == .actionFailed)
  }

  @Test func launchPolicy() async throws {
    let b = Bench()
    _ = try await b.run(Bench.playbook(when: [], then: ["I should see \"WEBDRIVER\""], copies: 3))
    #expect((b.device.launches, b.device.resets) == (1, 0))
    b.device = SimulatedDevice()
    _ = try await b.run(Bench.playbook(when: [], then: ["I should see \"WEBDRIVER\""], extra: ["reset": "\"perScenario\""], copies: 3))
    #expect((b.device.launches, b.device.resets) == (3, 3))
    b.device = SimulatedDevice()       // a failed scenario leaves an unknown screen behind
    let r = try await b.run(Bench.playbook(when: ["I tap \"Login\""], then: ["I should see \"nope\""], copies: 2))
    #expect(b.device.launches == 2)
    #expect(r.scenarios.map(\.status) == [.failed, .failed])
  }

  @Test func aLaunchStepRestartsAnAppThatWasUsed() async throws {
    let b = Bench()
    let r = try await b.run(Bench.playbook(copies: 2))
    #expect(r.status == .passed)
    #expect(b.device.launches == 2, "the second scenario must not inherit the first one's screen, even without `reset`")
  }

  @Test func filters() async throws {
    let b = Bench()
    let p = Bench.playbook(when: [], then: ["I should see \"WEBDRIVER\""], copies: 3)
    #expect(try await b.run(p) { $0.scenarioFilter = "login 2" }.scenarios.count == 1)
    #expect(try await b.run(p) { $0.tagFilter = ["smoke"] }.scenarios.count == 3)
    await #expect(throws: UnderstudyError.self) { try await b.run(p) { $0.tagFilter = ["other"] } }
  }
}

@Suite struct GuardRailTests {
  @Test func modelMayNotActItsWayPastAnAssertion() async throws {
    let b = Bench()
    let judge = StubJudge(passes: false)
    b.lanes.tree = StubTree { _ in .act([PlannedAction(kind: .tap, label: "Login")]) }
    b.lanes.judge = judge
    let r = try await b.run(Bench.playbook(when: [], then: ["the welcome banner should be visible"]))
    #expect(r.status == .failed)
    #expect(r.scenarios[0].steps[0].deviation == .assertionFailed)
    #expect(b.device.performed.isEmpty)
    #expect(!judge.seen.isEmpty)
  }

  @Test func actionReadAsACheckIsNotAPass() async throws {
    let b = Bench()
    b.lanes.tree = StubTree { _ in .assert(Assertion(kind: .visible, target: "WEBDRIVER", statement: "")) }
    let r = try await b.run(Bench.playbook(when: ["I log in as the demo user"], then: ["I should see \"WEBDRIVER\""]))
    #expect(r.scenarios[0].steps[0].status == .failed)
  }

  @Test func emptyActionListIsNotAPass() async throws {
    let b = Bench()
    b.lanes.tree = StubTree { _ in .act([]) }
    #expect(try await b.run(Bench.playbook(when: ["I do the thing"])).status == .failed)
  }

  @Test func uncheckableAssertionIsNeverAPass() async throws {
    let b = Bench()
    b.lanes.tree = StubTree { .assert(Assertion(kind: .freeform, statement: $0.step.text)) }
    let r = try await b.run(Bench.playbook(when: [], then: ["the page should look friendly"]))
    #expect(r.status == .error)
  }

  @Test func visionHitBecomesAReplayableElement() async throws {
    let b = Bench()
    b.lanes.vision = StubVision(point: Point(x: 250, y: 820))      // inside the Login tab
    let p = Bench.playbook(when: ["I tap the person icon at the bottom"], then: ["I should see \"input-email\""])
    let first = try await b.run(p)
    #expect(first.status == .passed, "\(first.scenarios[0].steps.compactMap(\.message))")
    #expect(first.scenarios[0].steps[0].lane == .vision)
    #expect(first.modelCalls == 1)
    let second = try await b.run(p)
    #expect((second.modelCalls, second.memoryHits, second.status) == (0, 1, .passed))
  }

  @Test func fallbackCountsTheFailedAttemptToo() async throws {
    let b = Bench()
    b.lanes.tree = FallbackDecider(StubTree { _ in throw UnderstudyError("down", "sidecar is down") },
                                   StubTree { _ in .act([PlannedAction(kind: .tap, label: "Login")]) })
    let r = try await b.run(Bench.playbook(when: ["open the login page"], then: ["I should see \"input-email\""]))
    #expect(r.status == .passed)
    #expect(r.modelCalls == 2)
  }
}

struct StubbornDecider: StepDecider {
  let name = "none"
  func decide(_ ctx: StepContext) async throws -> (StepIntent, ModelUsage) {
    (.unsupported(reason: "no idea"), ModelUsage(provider: "heuristic", lane: .heuristic, latencyMs: 0))
  }
}

func syncPhrases(_ ctx: StepContext) throws -> StepIntent {
  let q = ctx.step.text.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
  func ref(_ n: String) -> String? { ctx.tree.elements.last { $0.identifier == n || $0.label == n }?.ref }
  switch ctx.step.text {
  case let t where t.hasPrefix("the app is"): return .act([PlannedAction(kind: .launch)])
  case let t where t.hasPrefix("I tap"): return .act([PlannedAction(kind: .tap, ref: ref(q[0]))])
  case let t where t.hasPrefix("I enter"): return .act([PlannedAction(kind: .type, ref: ref(q[1]), text: q[0])])
  default: return .assert(Assertion(kind: .visible, target: q[0], statement: ctx.step.text))
  }
}

final class BrokenDevice: DeviceDriver, @unchecked Sendable {
  let info = SimulatedDevice.deviceInfo
  func launch(appId: String, resetState: Bool, arguments: [String]) async throws {}
  func terminate(appId: String) async throws {}
  func snapshot() async throws -> UITree { throw UnderstudyError("ax", "no permission") }
  func screenshot() async throws -> Screenshot { throw UnderstudyError("sck", "no permission") }
  func perform(_ action: DeviceAction, in tree: UITree?) async throws -> ActionOutcome { throw UnderstudyError("ax", "no permission") }
  func waitForSettle(quietMs: Int, timeoutMs: Int) async throws -> Double { 0 }
}
