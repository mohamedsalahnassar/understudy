import Foundation
import Testing
import UnderstudyCore
@testable import ModelKit

private func context(_ text: String, _ tree: UITree, keyword: StepKeyword = .when) -> StepContext {
  StepContext(step: PlaybookStep(keyword: keyword, effectiveKeyword: keyword, text: text, line: 1),
              scenario: "s", meta: PlaybookMeta(id: "p"), tree: tree)
}

private func actions(_ text: String, _ tree: UITree = loginScreen) -> [PlannedAction]? {
  if case let .act(a) = HeuristicDecider.intent(for: text, in: tree) { return a }
  return nil
}

private func target(_ text: String, _ tree: UITree = loginScreen) -> String? { actions(text, tree)?.first?.ref }

private func isUnsupported(_ text: String, _ tree: UITree = loginScreen) -> Bool {
  if case .unsupported = HeuristicDecider.intent(for: text, in: tree) { return true }
  return false
}

@Suite struct PhrasebookParsing {
  @Test(arguments: ["the app is launched", "app is launched", "I launch the app", "I open the app", "I open app."])
  func launch(_ s: String) { #expect(StepParser.parse(s) == .launch) }

  @Test(arguments: [
    #"I tap "X""#, #"I press "X""#, #"I click "X""#, #"I click on "X""#, #"I click on the "X""#, #"I tap on "X""#,
    #"i TAP the "X"."#, "I tap \u{201C}X\u{201D}",
  ])
  func tap(_ s: String) { #expect(StepParser.parse(s) == .tap(target: "X", kind: nil, quoted: true)) }

  @Test(arguments: ["button", "link", "switch", "field", "option"])
  func tapWithKind(_ kind: String) {
    #expect(StepParser.parse("I tap the \"X\" \(kind)") == .tap(target: "X", kind: kind, quoted: true))
    #expect(StepParser.parse("I press on \"X\" \(kind)") == .tap(target: "X", kind: kind, quoted: true))
  }

  @Test(arguments: [#"I tap the "Forms" tab"#, "I tap on the Forms tab", #"I open the "Forms" tab"#,
                    #"I open "Forms" tab"#, #"I click "Forms" tab"#, "I press Forms tab"])
  func tab(_ s: String) { #expect(StepParser.parse(s) == .tapTab(target: "Forms")) }

  @Test(arguments: [#"I enter "a b" into the "email" field"#, #"I enter "a b" into "email""#,
                    #"I type "a b" in the "email" input"#, #"I type "a b" into "email" field"#,
                    "I enter \"a b\" into the email field", #"I fill "email" with "a b""#,
                    #"I fill in the "email" field with "a b""#, #"I fill the "email" with "a b""#])
  func type(_ s: String) { #expect(StepParser.parse(s) == .type(value: "a b", field: "email")) }

  @Test func gesturesNameTheirElementLikeATap() {
    for s in [#"I long press "Milk""#, #"I long-press on "Milk""#, #"I press and hold the "Milk""#, #"I tap and hold "Milk""#] {
      #expect(StepParser.parse(s) == .longPress(on: .tap(target: "Milk", kind: nil, quoted: true)), "\(s)")
    }
    #expect(StepParser.parse(#"I swipe left on "Milk""#) == .swipeRow("left", on: .tap(target: "Milk", kind: nil, quoted: true)))
    #expect(StepParser.parse(#"I swipe right on the "Edit" button next to "Milk""#) == .swipeRow("right", on: .tapBeside(target: "Edit", kind: "button", neighbour: "Milk")))
    #expect(StepParser.parse("I long press the return key") == nil && StepParser.parse(#"I swipe up on "Milk""#) == nil)
    #expect(HeuristicDecider.isGesture(#"I long press "Milk""#) && !HeuristicDecider.isGesture(#"I tap "Milk""#) && !HeuristicDecider.isGesture("I swipe left"))
    let tree = UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: [
      UIElement(ref: "e1", role: "cell", label: "Milk", frame: Rect(x: 0, y: 100, width: 402, height: 44))], capturedAtMs: 0, captureMs: 0)
    #expect(HeuristicDecider.intent(for: #"I swipe left on "Milk""#, in: tree) == .act([PlannedAction(kind: .swipeRow, ref: "e1", label: "Milk", text: "left")]))
    #expect(HeuristicDecider.intent(for: #"I long press "Milk""#, in: tree) == .act([PlannedAction(kind: .longPress, ref: "e1", label: "Milk")]))
    guard case .unsupported = HeuristicDecider.intent(for: #"I long press "Bread""#, in: tree) else { Issue.record("found"); return }
  }

  @Test func aCardGoesByItsTitleWhenOnlyOneHasIt() {
    func element(_ ref: String, _ label: String, _ role: String = "button", y: Double) -> UIElement {
      UIElement(ref: ref, role: role, label: label, frame: Rect(x: 0, y: y, width: 402, height: 44))
    }
    func found(_ name: String, _ e: [UIElement]) -> String? {
      HeuristicDecider.findTap(name, kind: nil, quoted: true, in: UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: e, capturedAtMs: 0, captureMs: 0))?.ref
    }
    let card = element("e1", "Vacation, 25 Mar 2027 at 2:08 PM, 90, days left", y: 100)
    #expect(found("Vacation", [card]) == "e1" && found("vacation", [card]) == "e1")
    #expect(found("Vacation", [card, element("e2", "Vacation", y: 200)]) == "e2")                 // the whole name first
    #expect(found("Vacation", [card, element("e2", "Vacation, 1 Jan", y: 200)]) == nil)           // never one of two
    #expect(found("Vac", [card]) == nil && found("25 Mar 2027 at 2:08 PM", [card]) == nil)
    #expect(found("Vacation", [element("e1", "Vacation, soon", "text", y: 100)]) == nil)          // not a control
    #expect(found("Vacation", [element("e1", "Vacation, soon", y: 2000)]) == nil)                 // not on screen
  }

  @Test func clearScrollSwipeWaitBack() {
    #expect(StepParser.parse(#"I clear the "email" field"#) == .clear(field: "email"))
    #expect(StepParser.parse(#"I clear "email""#) == .clear(field: "email"))
    for d in ["up", "down"] { #expect(StepParser.parse("I scroll \(d)") == .scroll(d)) }
    for d in ["left", "right", "up", "down"] { #expect(StepParser.parse("I swipe \(d)") == .swipe(d)) }
    #expect(StepParser.parse("I wait 2 seconds") == .wait(ms: 2000))
    #expect(StepParser.parse("I wait 1 second") == .wait(ms: 1000))
    #expect(StepParser.parse("I wait 0.5 seconds") == .wait(ms: 500))
    #expect(StepParser.parse("I go back") == .back)
  }

  @Test func assertions() {
    for s in [#"I should see "X""#, #"I see "X""#, #"should see "X"."#] {
      #expect(StepParser.parse(s) == .check(.visible, target: "X", expected: nil))
    }
    for s in [#"I should not see "X""#, #"I do not see "X""#, #"I don't see "X""#] {
      #expect(StepParser.parse(s) == .check(.notVisible, target: "X", expected: nil))
    }
    for s in [#"the "F" field should contain "v""#, #"the "F" field should show "v""#,
              #"the "F" should contain "v""#, #""F" should show "v""#] {
      #expect(StepParser.parse(s) == .check(.textContains, target: "F", expected: "v"))
    }
    #expect(StepParser.parse("I should be on the Forms screen") == .check(.screen, target: "Forms", expected: nil))
    #expect(StepParser.parse(#"I should be on "Forms" screen"#) == .check(.screen, target: "Forms", expected: nil))
  }

  @Test(arguments: [
    "I enter valid login credentials", "I am on the login tab", "I should see a Success alert",
    "the alert should be closed when I click on OK", "if the keyboard is shown, I tap outside it",
    #"I tap "OK" and then wait"#, #"I tap the second "item" in the list"#, #"I should see "a" and "b""#,
    "I wait for the spinner", "I scroll to the bottom", "I drag the card to the left", "",
  ])
  func proseIsNotParsed(_ s: String) {
    #expect(StepParser.parse(s) == nil)
    #expect(isUnsupported(s))
  }

  /// The playbooks shipped with the repo must run without a model.
  @Test func everyCommittedPlaybookStepParses() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let dir = root.appendingPathComponent("playbooks/wdio")
    let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?
      .filter { $0.lastPathComponent.hasSuffix(".feature.md") } ?? []
    var checked = 0
    for file in files {
      for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
        guard let r = line.range(of: #"^\s*\* (Given|When|Then|And|But) "#, options: .regularExpression) else { continue }
        let step = String(line[r.upperBound...])
        #expect(StepParser.parse(step) != nil, "\(file.lastPathComponent): \(step)")
        checked += 1
      }
    }
    #expect(checked > 20)
  }
}

@Suite struct Resolution {
  @Test func identifiersWinAndLooseNamesMatch() {
    #expect(target(#"I tap "button-LOGIN""#) == "e9")
    #expect(target(#"I tap "LOGIN""#) == "e9")
    #expect(target(#"I tap "button-login-container""#) == "e3")
    #expect(target(#"I enter "a" into the "input-email" field"#) == "e7")
    #expect(target(#"I enter "a" into the "email" field"#) == "e7")
    #expect(target(#"I enter "a" into the "Email" field"#) == "e7")
    #expect(target(#"I enter "a" into the "password" field"#, signupScreen) == "e8")   // not repeat-password
    #expect(target(#"I enter "a" into the "repeat password" field"#, signupScreen) == "e10")
    #expect(target(#"I enter "a" into the "Confirm password" field"#, signupScreen) == "e10")
    #expect(target(#"I tap "button-SIGN UP""#, signupScreen) == "e11")
    #expect(target(#"I tap "sign up""#, signupScreen) == "e11")       // ci: the button beats the toggle's text
    #expect(target(#"I enter "a" into the "Type something" field"#, formsScreen) == "f4")
    #expect(target(#"I enter "a" into the "text input" field"#, formsScreen) == "f4")
    #expect(target(#"I tap "switch""#, formsScreen) == "f6")
    #expect(target(#"I tap "OK""#, successAlert) == "a3")
    #expect(target("I click on OK", successAlert) == "a3")
    #expect(target("I tap the Active button", formsScreen) == "f8")
  }

  // MARK: Review item 6: the wrong control or input

  /// The demo app as iOS really shows it: the buttons are plain texts, and the tab has the same name as one of them.
  static let iosLogin = tree([
    element("e1", "text", "Login / Sign up Form", (78, 57, 247, 36)), element("e2", "text", "Login", (118, 156, 57, 29)),
    element("e3", "text", "Sign up", (206, 156, 78, 29)), element("e5", "textField", "Email", id: "input-email", (69, 251, 303, 40)),
    element("e11", "text", "LOGIN", (177, 507, 48, 19)), element("e14", "tab", "Login", value: "selected", (115, 796, 57, 42)),
  ])

  @Test func theRequestedRoleIsEnforced() {
    #expect(target(#"I tap the "Login" button"#) == "e9", "the button, not the tab or the form selector")
    #expect(isUnsupported(#"I tap the "Forms" button"#), "only a tab is called Forms")
    #expect(isUnsupported(#"I tap the "Home" link"#))
    #expect(isUnsupported(#"I tap the "button-LOGIN" switch"#))
    #expect(isUnsupported(#"I tap the "button-LOGIN" field"#))
    #expect(isUnsupported(#"I tap the "input-email" button"#))
    #expect(target(#"I tap the "input-email" field"#) == "e7")
    #expect(target(#"I tap the "switch" switch"#, formsScreen) == "f6")
  }

  @Test func plainTextsMayBeButtonsButNotWhenInDoubt() {
    #expect(target(#"I tap the "Sign up" button"#, Self.iosLogin) == "e3")
    #expect(isUnsupported(#"I tap the "Login" button"#, Self.iosLogin), "Login or LOGIN: a model has to decide")
    #expect(isUnsupported(#"I tap "Login""#, Self.iosLogin), "the text or the tab")
    #expect(target(#"I tap "LOGIN""#, Self.iosLogin) == "e11", "the exact case settles it")
    #expect(target(#"I tap the "Login" tab"#, Self.iosLogin) == "e14")
  }

  @Test func whatWasTypedNamesNothing() {
    // "Password" was typed into the name field; "email" into the notes.
    let t = tree([element("a", "textField", "Name", id: "input-name", value: "Password", (0, 0, 300, 40)),
                  element("b", "secureTextField", "Secret", id: "input-secret", (0, 60, 300, 40)),
                  element("c", "textField", "Notes", id: "notes", value: "email", (0, 120, 300, 40))])
    #expect(isUnsupported(#"I enter "x" into the "Password" field"#, t))
    #expect(isUnsupported(#"I clear the "email" field"#, t))
    #expect(isUnsupported(#"I tap "Password""#, t))
    #expect(target(#"I enter "x" into the "name" field"#, t) == "a")
    let check = Assertion(kind: .textContains, target: "email", expected: "email", statement: "")
    #expect(DeterministicAssertions.check(check, tree: t) == nil, "no field is called email")
  }

  @Test func typedActionsCarryLocatorAndValue() throws {
    let a = try #require(actions(#"I enter "${password}" into the "input-password" field"#)?.first)
    #expect(a.kind == .type)
    #expect(a.ref == "e8")
    #expect(a.identifier == "input-password")
    #expect(a.text == "${password}")        // secret tokens reach the engine untouched
    #expect(actions(#"I clear the "email" field"#)?.first?.kind == .clear)
  }

  @Test func actionsWithoutAnElement() {
    #expect(actions("I scroll down") == [PlannedAction(kind: .scroll, text: "down")])
    #expect(actions("I swipe left") == [PlannedAction(kind: .swipe, text: "left")])
    #expect(actions("I wait 2 seconds") == [PlannedAction(kind: .wait, text: "2000")])
    #expect(actions("I go back") == [PlannedAction(kind: .pressKey, text: "back")])
    #expect(actions("the app is launched") == [PlannedAction(kind: .launch)])
  }

  @Test func tabsAreTabBarItems() {
    #expect(target(#"I tap the "Login" tab"#) == "t3")
    #expect(target("I tap on the Forms tab") == "t4")
    #expect(target("I tap on the login tab") == "t3")
    #expect(isUnsupported(#"I tap the "Sign up" tab"#))        // a tab bar is shown and has no such tab
    // Android-style tree without a tab role: the item at the bottom is the tab.
    let plain = tree([element("a", "button", "Profile", (100, 100, 80, 40)), element("b", "button", "Profile", (100, 820, 80, 40))])
    #expect(target(#"I tap the "Profile" tab"#, plain) == "b")
  }

  @Test func ambiguityIsLeftToAModel() {
    let two = tree([element("a", "button", "Delete", (10, 100, 80, 40)), element("b", "button", "Delete", (10, 300, 80, 40))])
    #expect(isUnsupported(#"I tap "Delete""#, two))
    let nested = tree([element("a", "button", "Delete", (10, 100, 80, 40)), element("b", "text", "Delete", (20, 110, 60, 20))])
    #expect(target(#"I tap "Delete""#, nested) == "a")
    let offscreen = tree([element("a", "button", "Buy", (10, 100, 80, 40)), element("b", "button", "Buy", (10, 2000, 80, 40))])
    #expect(target(#"I tap "Buy""#, offscreen) == "a")
  }

  @Test func unknownTargetsAreUnsupported() {
    #expect(isUnsupported(#"I tap "Checkout""#))
    #expect(isUnsupported("I tap the big red button"))
    #expect(isUnsupported("I tap login-container"))           // unquoted targets must be named outright
    #expect(isUnsupported(#"I enter "a" into the "city" field"#))
    #expect(isUnsupported(#"I enter "a" into the "Login" field"#))   // a button is not a field
  }

  @Test func deciderReportsItsLaneAndKeepsTheStatement() async throws {
    let (intent, usage) = try await HeuristicDecider().decide(context(#"I should see "Success""#, successAlert, keyword: .then))
    #expect(intent == .assert(Assertion(kind: .visible, target: "Success", statement: #"I should see "Success""#)))
    #expect(usage.lane == .heuristic && usage.provider == "heuristic")
  }
}
