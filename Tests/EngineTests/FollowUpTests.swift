import Foundation
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct InfrastructureTests {
  @Test func aModelThatIsDownIsNotAMissingElement() async throws {
    let b = Bench()
    b.lanes.tree = StubTree { _ in throw UnderstudyError("sidecar", "not running") }
    let r = try await b.run(Bench.playbook(when: ["open the login page"], copies: 2))
    #expect(r.status == .error)
    #expect(RunSession.exitCode(r.status) == 2)
    #expect(r.scenarios[0].steps[0].deviation == .infrastructure)
    #expect(r.scenarios[0].steps[0].message?.contains("not running") == true)
  }

  @Test func aModelThatAnswersNoIsStillAMissingElement() async throws {
    let b = Bench()
    b.lanes.tree = StubTree { _ in .unsupported(reason: "nothing like that") }
    let r = try await b.run(Bench.playbook(when: ["open the login page"]))
    #expect((r.status, r.scenarios[0].steps[0].deviation) == (.failed, .elementNotFound))
  }

  @Test func aBrokenLaneDoesNotMatterIfAnotherOneResolvesTheStep() async throws {
    let b = Bench()
    b.lanes.tree = StubTree { _ in throw UnderstudyError("sidecar", "not running") }
    b.lanes.planner = StubTree { _ in .act([PlannedAction(kind: .tap, label: "Login")]) }
    #expect(try await b.run(Bench.playbook(when: ["open the login page"], then: ["I should see \"input-email\""])).status == .passed)
  }

  /// Stops the run while a step waits, and while a model is thinking.
  @Test(arguments: ["I tap \"Checkout\"", "open the login page"]) func stoppingSaysSo(_ step: String) async throws {
    let b = Bench(), started = Gate()
    b.timing.resolveWindowMs = 60_000
    b.lanes.tree = SlowTree(started)
    let p = Bench.playbook(when: [step]), request = RunRequest(playbookPath: "x", outputRoot: b.root.path, memoryRoot: b.root.path)
    let runner = Runner(device: b.device, lanes: b.lanes, memory: nil, sink: nil, timing: b.timing)
    let run = Task { try await runner.run(p, request: request) }
    await started.wait()
    run.cancel()
    let r = try await run.value
    #expect(r.status == .error)
    #expect(r.scenarios[0].steps[0].message == "stopped by user")
  }
}

final class Gate: Sendable {
  private let s = AsyncStream<Void>.makeStream()
  func open() { s.continuation.yield() }
  func wait() async { for await _ in s.stream { return } }
}
struct SlowTree: StepDecider {
  let name = "slow", started: Gate
  init(_ g: Gate) { started = g }
  func decide(_ ctx: StepContext) async throws -> (StepIntent, ModelUsage) {
    started.open()
    try await Task.sleep(nanoseconds: 60_000_000_000)
    throw UnderstudyError("test", "was not cancelled")
  }
}

@Suite struct NamedSecretTests {
  @Test func names() {
    for k in ["password", "userPassword", "api_token", "apiKey", "card-pin", "PIN", "clientSecret", "userPin", "otp"] { #expect(TemplateData.namesASecret(k), "\(k)") }
    for k in ["email", "shipping", "opinion", "username", "typed", "pink"] { #expect(!TemplateData.namesASecret(k), "\(k)") }
  }

  @Test func aSpelledOutPasswordIsTypedButNotWritten() async throws {
    let b = Bench(), rec = Recorder()
    let p = Bench.playbook(when: Array(Bench.login[0..<3]) + ["I enter \"${password}\" into the \"input-password\" field", "I tap \"button-LOGIN\""],
                           data: ["password": "hunter2-long"])
    for hits in [0, 5] {
      let r = try await b.run(p, sink: rec)
      #expect((r.status, r.memoryHits) == (.passed, hits))
      #expect(r.scenarios[0].steps[3].text.contains("••••"))
    }
    #expect(b.device.performed.contains { if case .typeText(_, "hunter2-long") = $0 { return true }; return false })
    #expect(!b.everythingWritten().contains("hunter2"))
    #expect(!"\(rec.events)".contains("hunter2"))
  }

  @Test func withoutAPolicyNothingLeavesTheMachine() {
    #expect(RunRequest(playbookPath: "p", outputRoot: "o", memoryRoot: "m").policy == .local)
  }
}

@Suite struct ResetWarningTests {
  /// adb clears an app's data itself; only the simulator needs the .app to do it.
  @Test(.disabled(if: EngineEnv.value("APP_UNDER_TEST") != nil || Factory.usesSimulatedDevice))
  func onlyTheSimulatorNeedsTheAppToReset() {
    #expect(Factory.resetLimitation(for: .android) == nil)
    #expect(Factory.resetLimitation(for: .ios)?.contains("keeps its stored data") == true)
  }
}
