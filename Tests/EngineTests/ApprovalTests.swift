import Foundation
import Testing
import UnderstudyCore
@testable import Engine

/// What a judge approved becomes a check that needs no model, but only on the exact screen it approved.
@Suite struct ApprovalTests {
  static let claim = "a confirmation saying the login succeeded is shown"
  static let boom = StubTree { _ in throw UnderstudyError("test", "the tree model must not be asked") }
  func why(_ r: RunResult) -> Comment { "\(r.scenarios.flatMap(\.steps).compactMap(\.message))" }

  @Test func outcomeGoesStraightToTheJudgeAndReplaysWithoutModels() async throws {
    let b = Bench(), tree = Self.boom, judge = StubJudge(passes: true)
    b.lanes.tree = tree; b.lanes.judge = judge
    let p = Bench.playbook(then: [Self.claim])
    let first = try await b.run(p)
    #expect(first.status == .passed, why(first))
    #expect(first.modelCalls == 1, "only the judge")
    #expect(first.scenarios[0].steps[5].lane == .judge)
    #expect(tree.seen.isEmpty)
    let second = try await b.run(p) { $0.expectZeroModelCalls = true }
    #expect(second.status == .passed, why(second))
    #expect((second.modelCalls, second.memoryHits) == (0, 6))
    #expect(second.scenarios[0].steps[5].lane == .memory)
    #expect(judge.seen.count == 1)
  }

  @Test func replayWaitsForTheApprovedScreenBeforeAskingAgain() async throws {
    let b = Bench(), judge = StubJudge(passes: true)
    b.lanes.judge = judge
    let p = Bench.playbook(then: [Self.claim])
    #expect(try await b.run(p).status == .passed)
    var o = SimulatedDevice.Options(); o.alertDelaySnapshots = 3
    b.device = SimulatedDevice(options: o); b.timing.assertWindowMs = 10_000
    let r = try await b.run(p) { $0.expectZeroModelCalls = true }
    #expect(r.status == .passed, why(r))
    #expect(judge.seen.count == 1)
  }

  @Test func aDifferentScreenIsJudgedAgainAndMayFail() async throws {
    let b = Bench()
    b.lanes.judge = StubJudge(passes: true)
    let p = Bench.playbook(when: ["I tap \"Login\"", "I enter \"<user>\" into the \"input-email\" field"], then: ["the form is complete"], data: ["user": "a@b.c"])
    #expect(try await b.run(p).status == .passed)
    // Only a field's value differs. The step reads the same, so nothing but the screen can tell the runs apart.
    let no = StubJudge(passes: false); b.lanes.judge = no
    let r = try await b.run(p) { $0.data = ["user": "x"] }
    #expect(no.seen.count == 1)
    #expect(r.status == .failed)
    #expect(r.scenarios[0].steps[2].deviation == .assertionFailed)
    #expect(r.scenarios[0].steps[2].lane == .judge)
    // The approval of the good screen survives, and still needs no model.
    let again = try await b.run(p) { $0.expectZeroModelCalls = true }
    #expect(again.status == .passed, why(again))
  }

  @Test func noMemoryAsksTheJudgeEveryTime() async throws {
    let b = Bench(), judge = StubJudge(passes: true)
    b.lanes.judge = judge
    for _ in 1...2 { #expect(try await b.run(Bench.playbook(then: [Self.claim])) { $0.useMemory = false }.modelCalls == 1) }
    #expect(judge.seen.count == 2)
  }

  @Test func claimsAboutLooksAreNeverCompiled() async throws {
    let b = Bench()
    b.lanes.judge = StubJudge(passes: true)
    let p = Bench.playbook(when: ["I tap \"Login\""], then: ["the submit button is blue"])
    for _ in 1...2 { #expect(try await b.run(p).modelCalls == 1) }
  }

  @Test func approvalFromAFailedScenarioIsNotKept() async throws {
    let b = Bench()
    b.lanes.judge = StubJudge(passes: true)
    #expect(try await b.run(Bench.playbook(then: [Self.claim, "I should see \"nope\""])).status == .failed)
    #expect(!b.memory.all.contains { $0.needsApprovedScreen })
  }

  @Test func aStepThatActsAndClaimsStillActsOnReplay() async throws {
    let b = Bench()
    b.lanes.tree = StubTree { _ in .act([PlannedAction(kind: .tap, label: "Login")]) }
    b.lanes.judge = StubJudge(passes: true)
    let p = Bench.playbook(when: [], then: ["I open the login page and the form is shown"])
    for n in 1...2 {
      let r = try await b.run(p)
      #expect(r.status == .passed, why(r))
      #expect(b.device.performed.count == n)
    }
  }

  @Test func wording() {
    for t in [Self.claim, "the menu is open", "the second option is selected", "I should see \"tap here\"", "no error is displayed"] { #expect(StepLanguage.statesOutcomeOnly(t), "\(t)") }
    for t in ["I tap \"OK\"", "I open the menu and the list is shown"] { #expect(!StepLanguage.statesOutcomeOnly(t), "\(t)") }
    for t in ["the title is red", "the logo is shown", "the form should look complete", "the button is at the bottom"] { #expect(StepLanguage.dependsOnLooks(t), "\(t)") }
    for t in [Self.claim, "I should see \"Red shoes\"", "the order is confirmed"] { #expect(!StepLanguage.dependsOnLooks(t), "\(t)") }
  }

  @Test func digestSeesWhatTheSignatureMisses() {
    func t(_ label: String, _ value: String, _ enabled: Bool = true) -> UITree {
      UITree(platform: .ios, screenSize: Point(x: 1, y: 1), elements: [
        UIElement(ref: "e1", role: "text", label: label, identifier: "total", value: value, frame: Rect(x: 0, y: 0, width: 1, height: 1), enabled: enabled)], capturedAtMs: 0, captureMs: 0)
    }
    let a = t("Total", "3")
    for other in [t("Total", "4"), t("Sum", "3"), t("Total", "3", false)] {
      #expect(a.signature() == other.signature())
      #expect(a.contentDigest() != other.contentDigest())
    }
    #expect(a.contentDigest() == t("Total", "3").contentDigest())
  }

  @Test func onlyTheNewestApprovedScreensAreKept() throws {
    let b = Bench(), m = b.memory
    func k(_ s: String) -> MemoryKey { MemoryKey(playbookId: "wdio.login", platform: .ios, scenario: "s", step: "x", signature: s) }
    for i in 1...8 { try m.record(k("screen:\(i)"), assertion: Assertion(kind: .freeform, statement: "x"), lane: .judge) }
    #expect(m.count == DecisionMemory.maxApprovedScreens)
    #expect(m.approval(k("screen:8")) != nil && m.approval(k("screen:3")) == nil)
  }
}
