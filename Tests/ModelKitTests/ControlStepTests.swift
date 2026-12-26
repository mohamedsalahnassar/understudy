import Testing
import UnderstudyCore
@testable import ModelKit

@Suite struct ControlStepTests {
  @Test func readsTheThreeForms() {
    #expect(ControlStep.parse("I tap \"+\" 3 times") == .times("I tap \"+\"", 3))
    #expect(ControlStep.parse("I tap \"+\" twice.") == .times("I tap \"+\"", 2))
    #expect(ControlStep.parse("I scroll down until I see \"Terms\"") == .until("I scroll down", goal: "I see \"Terms\"", limit: 20))
    #expect(ControlStep.parse("I tap \"More\" until I do not see \"More\", at most 40 times") == .until("I tap \"More\"", goal: "I do not see \"More\"", limit: 40))
    #expect(ControlStep.parse("if I see \"Rate us\", I tap \"Not now\"") == .onlyIf(condition: "I see \"Rate us\"", then: "I tap \"Not now\""))
  }
  @Test func leavesEverythingElseAlone() {
    for t in ["I tap \"3 times\"", "I should see \"3 times\"", "I should see \"X\" 3 times", "I tap \"until I see\"", "the app is launched 2 times", "I tap \"X\" 0 times", "I tap \"X\" 101 times",
              "if I see \"X\", I should see \"Y\"", "if the keyboard is shown, I tap \"Done\"", "I dance until I see \"X\"", "I tap \"X\"", "I wait 2 seconds"] {
      #expect(ControlStep.parse(t) == nil, "\(t)")
    }
  }
  @Test func needsNoModel() {
    #expect(HeuristicDecider.reads("I scroll down until I see \"Terms\""))
    #expect(!HeuristicDecider.reads("I scroll until the end"))
    #expect(ControlStep.assertion("I do not see \"X\"")?.kind == .notVisible)
  }
}
