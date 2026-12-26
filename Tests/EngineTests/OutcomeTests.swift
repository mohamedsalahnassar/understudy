import Foundation
import Testing
import UnderstudyCore
@testable import Engine

/// Review item 4: an outcome is checked, never brought about; a step that does both is checked afterwards.
@Suite struct OutcomeTests {
  static func tapping(_ ref: String) -> StubTree { StubTree { _ in .act([PlannedAction(kind: .tap, ref: ref)]) } }
  static let menu = numbered([part("button", "Menu", 0, 0), part("text", "Milk", 0, 60)])
  static let outcomes = ["the menu opens", "the menu should open", "the menu is open", "the search results are listed", "the submit button is enabled", "I can open the menu",
                         "I check that the menu is open", "the settings page loads"]

  /// With no judge there is nothing that could confirm the outcome, so the step must not pass.
  @Test(arguments: outcomes) func anOutcomeIsNeverActedOut(_ text: String) async throws {
    for judge in [nil, StubJudge(passes: false)] {
      let b = Bench(), d = PosterDevice(Self.menu)
      b.lanes.tree = Self.tapping("e1"); b.lanes.vision = StubVision(point: Point(x: 10, y: 10)); b.lanes.judge = judge
      let r = try await b.run(on: d, Bench.playbook(when: [], then: [text, "I should see \"Milk\""]))
      #expect(r.status != .passed)
      #expect(d.tapped.isEmpty, "\(d.tapped)")
    }
  }

  @Test(arguments: [(StepKeyword.when, "I open the menu and the list is shown"), (.when, "I tap the menu, then the list opens"), (.then, "I open the menu and the list is shown"),
                    (.then, "the menu should be closed when I tap on it"), (.then, "I tap the menu and the list opens")])
  func anActionWithAnOutcomeIsCheckedAfterwards(_ keyword: StepKeyword, _ text: String) async throws {
    for passes in [true, false] {
      for byVision in [true, false] {
        let b = Bench(), d = PosterDevice(Self.menu), judge = StubJudge(passes: passes)
        b.lanes.judge = judge
        if byVision { b.lanes.vision = StubVision(point: Point(x: 10, y: 10)) } else { b.lanes.tree = Self.tapping("e1") }
        let r = try await b.run(on: d, keyword == .when ? Bench.playbook(when: [text], then: ["I should see \"Milk\""]) : Bench.playbook(when: [], then: [text]))
        #expect((r.status == .passed) == passes)
        #expect(d.tapped == ["?:Menu"])
        #expect(!judge.seen.isEmpty)
      }
    }
  }

  @Test func withoutAJudgeAnOutcomeCannotBeConfirmed() async throws {
    let b = Bench(), d = PosterDevice(Self.menu)
    b.lanes.tree = Self.tapping("e1")
    #expect(try await b.run(on: d, Bench.playbook(when: ["I open the menu and the list is shown"], then: ["I should see \"Milk\""])).status != .passed)
  }

  @Test func anActionIsNotSatisfiedByLooking() async throws {
    let b = Bench(), d = PosterDevice(Self.menu)
    b.lanes.tree = StubTree { .assert(Assertion(kind: .freeform, statement: $0.step.text)) }
    b.lanes.judge = StubJudge(passes: true)
    let r = try await b.run(on: d, Bench.playbook(when: [], then: ["I dismiss the menu", "I should see \"Milk\""]))
    #expect(r.scenarios[0].steps[0].status == .failed)
  }

  @Test func visionMayNotSwapANamedTargetForAnother() async throws {
    // The grounding model always points somewhere. "Checkout" is not on this screen.
    let b = Bench(), d = PosterDevice(Self.menu)
    b.lanes.vision = StubVision(point: Point(x: 10, y: 10))
    #expect(try await b.run(on: d, Bench.playbook(when: ["I tap \"Checkout\""], then: ["I should see \"Milk\""])).status == .failed)
    #expect(d.tapped.isEmpty)
    #expect(try await b.run(on: d, Bench.playbook(when: ["I press the hamburger symbol"], then: ["I should see \"Milk\""])).status == .passed)
  }
}
