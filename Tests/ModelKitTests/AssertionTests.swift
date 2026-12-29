import Testing
import UnderstudyCore
@testable import ModelKit

private func verdict(_ step: String, _ tree: UITree) -> Bool? {
  guard case let .assert(a) = HeuristicDecider.intent(for: step, in: tree) else { return nil }
  return DeterministicAssertions.check(a, tree: tree)?.passed
}

@Suite struct DeterministicAssertionTests {
  @Test func presenceAndAbsence() {
    #expect(verdict(#"I should see "Success""#, successAlert) == true)
    #expect(verdict(#"I should see "logged in""#, successAlert) == true)
    #expect(verdict(#"I should see "Welcome back, tester!""#, successAlert) == false)     // acceptance A7
    #expect(verdict(#"I should not see "You are logged in!""#, successAlert) == false)
    #expect(verdict(#"I should not see "You are logged in!""#, loginScreen) == true)
    #expect(verdict(#"I should see "button-LOGIN""#, loginScreen) == true)
  }

  @Test func shortWordsMatchWholeWordsOnly() {
    #expect(verdict(#"I should see "OK""#, tree([element("a", "text", "Book now", (10, 10, 90, 20))])) == false)
    #expect(verdict(#"I should see "OK""#, successAlert) == true)
  }

  @Test func nearMissesGoToTheJudge() {
    // Present but scrolled off screen.
    let off = tree([element("a", "text", "Title", (10, 10, 90, 20)), element("b", "text", "Terms of use", (10, 2000, 90, 20))])
    #expect(verdict(#"I should see "Terms of use""#, off) == nil)
    // Split over two elements.
    let split = tree([element("a", "text", "Total:", (10, 10, 50, 20)), element("b", "text", "42 EUR", (70, 10, 60, 20))])
    #expect(verdict(#"I should see "Total: 42 EUR""#, split) == nil)
    // Nothing captured at all.
    #expect(verdict(#"I should see "x""#, tree([])) == nil)
  }

  @Test func typographicQuotesAreNotADifference() {
    let t = tree([element("a", "text", "Don\u{2019}t Allow", (10, 10, 90, 20))])
    #expect(verdict(#"I should see "Don't Allow""#, t) == true)
  }

  @Test func fieldContents() {
    #expect(verdict(#"the "input-text-result" field should contain "Hello, this is a demo app""#, formsScreen) == true)
    #expect(verdict(#"the "text-input" field should contain "demo app""#, formsScreen) == true)
    #expect(verdict(#"the "switch-text" should contain "Click to turn the switch ON""#, formsScreen) == true)
    #expect(verdict(#"the "switch-text" should contain "Click to turn the switch OFF""#, formsScreen) == false)
    #expect(verdict(#"the "switch" should contain "0""#, formsScreen) == true)
    #expect(verdict(#"the "nothing-here" field should contain "a""#, formsScreen) == nil)
    let wrapped = tree([element("w", "other", id: "result", (0, 0, 300, 60), children: ["c"]),
                        element("c", "text", "42", (10, 10, 30, 20))])
    #expect(verdict(#"the "result" should show "42""#, wrapped) == true)
    let typed = tree([element("p", "secureTextField", "Password", id: "input-password", value: "\u{2022}\u{2022}\u{2022}", (0, 0, 300, 40))])
    #expect(verdict(#"the "input-password" field should contain "abc""#, typed) == nil)
  }

  // MARK: Review item 5: contradictory or empty expectations

  @Test func aWordInsideAnotherWordIsNotThatWord() {
    let failed = tree([element("a", "text", "Unsuccessful", (10, 10, 190, 20)), element("b", "text", "Login was unsuccessful", (10, 40, 190, 20))])
    #expect(verdict(#"I should see "Success""#, failed) == false, "a hard no: the judge must not get a say either")
    #expect(verdict(#"I should see "successful""#, failed) == false)
    #expect(verdict(#"I should not see "Success""#, failed) == true)
    let amounts = tree([element("a", "text", "1.50", id: "price", (10, 10, 90, 20)), element("b", "text", "-20", id: "balance", (10, 40, 90, 20)),
                        element("c", "text", "$42, paid", id: "total", (10, 70, 90, 20))])
    #expect(verdict(#"the "price" should contain "50""#, amounts) == false)
    #expect(verdict(#"the "price" should contain "1""#, amounts) == false)
    #expect(verdict(#"the "balance" should contain "20""#, amounts) == false)
    #expect(verdict(#"the "total" should contain "42""#, amounts) == true)
    // Chinese has no spaces between words, so there is no boundary to ask for.
    let chinese = tree([element("a", "text", "\u{8BF7}\u{767B}\u{5F55}\u{8D26}\u{53F7}", (10, 10, 90, 20))])
    #expect(verdict("I should see \"\u{767B}\u{5F55}\"", chinese) == true)
  }

  private func says(_ text: String, _ wanted: String) -> Bool? {
    verdict("I should see \"\(wanted)\"", tree([element("a", "text", text, (10, 10, 190, 20))]))
  }

  @Test(arguments: [("Not paid", "Paid"), ("You are not logged in", "logged in"), ("This order has not yet been paid", "paid"), ("Order isn\u{2019}t confirmed", "confirmed"),
                    ("No longer active", "active"), ("Cannot be delivered", "delivered"), ("Don't Allow", "Allow"), ("Nicht bezahlt", "bezahlt"), ("Non pay\u{00E9}", "pay\u{00E9}"),
                    ("\u{063A}\u{064A}\u{0631} \u{0645}\u{062F}\u{0641}\u{0648}\u{0639}", "\u{0645}\u{062F}\u{0641}\u{0648}\u{0639}")])
  func theOppositeIsNotThatText(_ text: String, _ wanted: String) {
    #expect(says(text, wanted) == false, "a hard no: the judge must not get a say either")
    #expect(says(text, text) == true, "written in full it is what the screen says")
  }

  @Test(arguments: [("Paid", "Paid"), ("Paid, not shipped", "Paid"), ("Not shipped. Paid", "Paid"), ("Not shipped\nPaid", "Paid"), ("Don't have an account? Sign up", "Sign up"),
                    ("Order no 12345", "12345"), ("Order No. 12345", "12345"), ("Not paid", "Not paid"), ("Note: paid", "paid"), ("Not paid (last month: paid)", "paid")])
  func aNotElsewhereChangesNothing(_ text: String, _ wanted: String) { #expect(says(text, wanted) == true) }

  @Test func theOppositeInOnePlaceDoesNotHideTheTextInAnother() {
    let both = tree([element("a", "text", "Order 1: not paid", (10, 10, 190, 20)), element("b", "text", "Order 2: paid", (10, 40, 190, 20))])
    #expect(verdict(#"I should see "Paid""#, both) == true)
    let field = tree([element("a", "text", "Not paid", id: "status", (10, 10, 190, 20))])
    #expect(verdict(#"the "status" should contain "paid""#, field) == false)
    #expect(verdict(#"I should not see "Paid""#, field) == false, "never looser than it was")
  }

  @Test func anIdentifierLeftBehindIsNotTheText() {
    let renamed = tree([element("a", "text", "Amount due", id: "total", (10, 10, 190, 20)), element("b", "button", "Sign in", id: "button-LOGIN", (10, 40, 190, 20)),
                        element("c", "image", id: "logo", (10, 70, 190, 20))])
    #expect(verdict(#"I should see "Total""#, renamed) == false)
    #expect(verdict(#"I should see "button-LOGIN""#, renamed) == true, "clearly meant as an identifier")
    #expect(verdict(#"I should see "logo""#, renamed) == true, "it shows no text of its own")
  }

  @Test func theReasonNamesTheTextItWasFoundIn() {
    let t = tree([element("a", "text", "Paid by card", (10, 10, 190, 20))])
    #expect(DeterministicAssertions.check(Assertion(kind: .visible, target: "Paid", statement: ""), tree: t)?.reason == "\"Paid\" is on screen, in \"Paid by card\" (@a)")
  }

  @Test func anEmptyExpectationChecksThatTheFieldIsEmpty() {
    func field(_ value: String?, role: String = "textField") -> UITree { tree([element("a", role, "Email", id: "input-email", value: value, (0, 0, 300, 40))]) }
    #expect(verdict(#"the "input-email" field should contain """#, field("a@b.c")) == false)
    #expect(verdict(#"the "input-email" field should contain """#, field(nil)) == true)
    #expect(verdict(#"the "input-email" field should contain """#, field("\u{2022}\u{2022}", role: "secureTextField")) == false)
    for kind in [Assertion.Kind.textEquals, .textContains] {
      #expect(DeterministicAssertions.check(Assertion(kind: kind, target: "switch-text", expected: "", statement: ""), tree: formsScreen)?.passed == false)
    }
  }

  @Test func aPlaceholderIsNotAValue() {
    let empty = tree([element("a", "textField", "Type something", id: "text-input", (0, 0, 300, 40))])
    #expect(verdict(#"the "text-input" field should contain "Type something""#, empty) == false)
    let wrapped = tree([element("w", "other", id: "row", (0, 0, 300, 60), children: ["a"]), element("a", "textField", "Type something", (0, 0, 300, 40))])
    #expect(verdict(#"the "row" should contain "Type something""#, wrapped) == false)
  }

  @Test func textInAnInputIsNotAnEcho() {
    let onlyTyped = tree([element("a", "textField", "Type something", id: "text-input", value: "Hello", (0, 0, 300, 40))])
    #expect(verdict(#"I should see "Hello""#, onlyTyped) == false, "the test typed that itself")
    #expect(verdict(#"I should not see "Hello""#, onlyTyped) == false, "it is on screen all the same")
    #expect(verdict(#"the "text-input" field should contain "Hello""#, onlyTyped) == true)
    let echo = DeterministicAssertions.check(Assertion(kind: .visible, target: "Hello, this is a demo app", statement: ""), tree: formsScreen)
    #expect(echo?.passed == true && echo?.reason.contains("@f5") == true, "the text element, not the input")
  }

  @Test func exactMeansExact() {
    func equals(_ expected: String) -> Bool? {
      DeterministicAssertions.check(Assertion(kind: .textEquals, target: "switch-text", expected: expected, statement: ""), tree: formsScreen)?.passed
    }
    #expect(equals("Click to turn the switch ON") == true)
    #expect(equals("Click to turn the switch") == false)
    #expect(equals("click to turn the switch on") == false)
    #expect(verdict(#"the "switch-text" should be "Click to turn the switch ON""#, formsScreen) == true)
    #expect(verdict(#"the "switch-text" should be "Click to turn the switch""#, formsScreen) == false)
  }

  @Test func anIdentifierOnlyCountsInFull() {
    let t = tree([element("a", "other", id: "login-success-placeholder", (0, 0, 300, 40)), element("b", "text", "Try again", (0, 60, 300, 40))])
    #expect(verdict(#"I should see "success""#, t) == false)
    #expect(verdict(#"I should see "login-success-placeholder""#, t) == true)
  }

  @Test func differencesInSpacingStillGoToTheJudge() {
    #expect(verdict(#"I should see "42 EUR""#, tree([element("a", "text", "42EUR", (10, 10, 60, 20))])) == nil)
  }

  @Test func screens() {
    #expect(verdict("I should be on the Forms screen", formsScreen) == true)
    #expect(verdict("I should be on the Login screen", loginScreen) == true)
    // The tab called Login is on every screen; it must not satisfy this.
    #expect(verdict("I should be on the Login screen", formsScreen) == nil)
    #expect(verdict("I should be on the Forms screen", successAlert) == nil)
  }

  @Test func freeformIsNeverDecidedHere() {
    #expect(DeterministicAssertions.check(Assertion(kind: .freeform, statement: "it looks nice"), tree: loginScreen) == nil)
  }
}
