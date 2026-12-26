import Foundation
import Testing
import UnderstudyCore
@testable import ModelKit

private let cart = tree([
  element("a", "text", "2 items in your cart", (10, 100, 200, 20)),
  element("b", "button", "Checkout", (10, 200, 200, 40)),
  element("c", "switch", "Gift wrap", (10, 300, 60, 30)),
])

private struct Always: AssertionJudge {
  let passed: Bool
  var name: String { "always" }
  func judge(_ a: Assertion, tree: UITree, screenshot: Screenshot?) async throws -> (Verdict, ModelUsage) {
    (Verdict(passed: passed, reason: "r"), ModelUsage(provider: name, lane: .judge, latencyMs: 0))
  }
}

@Suite struct ClaimTests {
  private func settled(_ s: String) -> Bool? { ClaimCheck.run(s, cart)?.passed }

  @Test func countsAreSettledFromTheElements() {
    #expect(settled("there are 2 items") == true)
    #expect(settled("I should see 3 items in the cart") == false)
    #expect(settled("One switch is shown") == nil)                 // singular: not a count claim
    #expect(settled("Three switches are shown") == false)
    #expect(settled("Six contacts are listed") == nil)             // nothing to count with
  }

  @Test func absencesAreSettledWhenTheElementsCan() {
    #expect(settled("There is no Checkout") == false)
    #expect(settled("No \"Delete\" is shown") == true)
    #expect(settled("there is no error banner") == nil)
  }

  private func verdict(_ claim: String, _ passed: Bool = true) async throws -> Verdict {
    try await CorroboratedJudge(Always(passed: passed)).judge(Assertion(kind: .freeform, statement: claim), tree: cart, screenshot: nil).0
  }

  @Test func aLocalYesNeedsTheScreenToBackIt() async throws {
    #expect(try await verdict("The checkout button is shown").passed)
    let no = try await verdict("A success message is shown")
    #expect(!no.passed && no.reason.hasPrefix("could not verify"))
    #expect(try await verdict("No success alert is shown").passed)
    #expect(try await !verdict("The checkout button is shown", false).passed)
  }

  @Test func textsTheModelQuotedBackItsYes() {
    #expect(ClaimEvidence.supports("a confirmation saying the order succeeded is shown", tree: cart, texts: [], reason: "it shows 'Checkout' in a button"))
    #expect(!ClaimEvidence.supports("a confirmation saying the order succeeded is shown", tree: cart, texts: [], reason: "it shows 'Thanks' in a banner"))
  }

  @Test func ocrOnlyRulesOut() {
    let texts = [OCRText(text: "Order confirmed", frame: Rect(x: 0, y: 0, width: 100, height: 20), confidence: 1)]
    #expect(ClaimEvidence.missingText("a \"Payment failed\" alert appears", tree: cart, texts: texts) == "Payment failed")
    #expect(ClaimEvidence.missingText("the title says \"Order confirmed\"", tree: cart, texts: texts) == nil)
    #expect(ClaimEvidence.missingText("\"Nope\" is not shown", tree: cart, texts: texts) == nil)
    #expect(ClaimEvidence.missingText("\"Nope\" is shown", tree: cart, texts: []) == nil)
  }

  @Test func theClaudeAnswerIsReadFromTheResultEvent() throws {
    func out(_ result: String, error: Bool = false) -> CodexProcessOutput {
      let line = String(decoding: try! JSONSerialization.data(withJSONObject: ["type": "result", "is_error": error, "result": result,
                                                                            "usage": ["input_tokens": 5, "output_tokens": 7]] as [String: Any]), as: UTF8.self)
      return CodexProcessOutput(stdout: "{\"type\":\"system\"}\n" + line + "\n", stderr: "", exitCode: 0)
    }
    let (v, i, o) = try ClaudeCLIJudge.parse(out("```json\n{\"verdict\": false, \"reason\": \"no\"}\n```"))
    #expect((v.passed, v.reason, i, o) == (false, "no", 5, 7))
    #expect(throws: UnderstudyError.self) { try ClaudeCLIJudge.parse(out("limit reached", error: true)) }
    #expect(throws: UnderstudyError.self) { try ClaudeCLIJudge.parse(out("yes")) }
  }
}

private let contacts = tree([
  element("a", "text", "David Taylor", (10, 300, 200, 20)),
  element("b", "text", "John Appleseed", (10, 200, 200, 20)),
  element("c", "tab", "Collections", (10, 800, 100, 40)),
  element("d", "tab", "Library", (150, 800, 100, 40)),
])

@Suite struct ClaimPositionTests {
  private func backed(_ claim: String, _ reason: String = "") -> Bool {
    ClaimEvidence.supports(claim, tree: contacts, texts: [], reason: reason)
  }

  @Test func aPositionIsCheckedWhereTheElementsSit() {
    #expect(backed("\"John Appleseed\" is listed above \"David Taylor\""))
    #expect(!backed("\"David Taylor\" is listed above \"John Appleseed\""))
    #expect(backed("The \"Collections\" tab is to the left of the \"Library\" tab"))
    #expect(!backed("The \"Library\" tab is to the left of the \"Collections\" tab"))
    #expect(backed("\"David Taylor\" is below \"John Appleseed\""))
  }

  @Test func aPositionWithAnUnknownPartFallsBackToTheNamesAndOtherRules() {
    #expect(ClaimEvidence.relationHolds("\"David Taylor\" is above \"Nobody\"", tree: contacts, texts: []) == nil)
    #expect(ClaimEvidence.relationHolds("The \"Collections\" tab is shown", tree: contacts, texts: []) == nil)
  }

  @Test func aCountIsBackedWhenTheModelNamesEveryOneAndTheyAreThere() {
    let shown = Set(TargetCheck.words("David Taylor John Appleseed Kate Bell"))
    #expect(ClaimEvidence.listed("The screen shows a list of three contacts: David Taylor, John Appleseed, and Kate Bell. There are no others.",
                                 matches: "Three contacts are listed", shown: shown))
    #expect(!ClaimEvidence.listed("The screen shows a list of three contacts: David Taylor, John Appleseed, and Kate Bell.",
                                  matches: "Four contacts are listed", shown: shown))
    #expect(!ClaimEvidence.listed("It lists three contacts: David Taylor, John Appleseed, and Anna Haro.",
                                  matches: "Three contacts are listed", shown: shown))
    #expect(!ClaimEvidence.listed("It shows three contacts.", matches: "Three contacts are listed", shown: shown))
  }
}
