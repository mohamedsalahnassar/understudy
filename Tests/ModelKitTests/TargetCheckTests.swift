import Testing
import UnderstudyCore
@testable import ModelKit

@Suite struct TargetCheckTests {
  @Test(arguments: [("Open General settings", "General"), ("Show information about this phone", "About"), ("Open the more options menu", "More"),
                    ("Deny the contacts permission request", "Don\u{2019}t Allow"), ("Get past the What's New screen", "Continue"), ("Add a new card", "Add Card"),
                    ("Create a new shortcut", "New Shortcut"), ("Go back to the main Settings page", "Navigate up"), ("Start pairing a new device", "Pair new device"),
                    ("I submit the login form", "LOGIN button-LOGIN"), ("I log in", "Login"), ("I dismiss the confirmation", "OK"), ("I acknowledge it", "OK"), ("I put it in the email address box", "Email input-email"), ("Open it", "")])
  func fits(_ step: String, _ name: String) { #expect(TargetCheck.fits(step: step, name: name)) }

  @Test(arguments: [("Switch to the Browse tab", "Shared"), ("Add a new card", "New Shortcut"), ("Switch to the Browse tab", "Continue"), ("Submit the login form", "Continue"), ("Open the shopping cart", "OK"),
                    ("Open the more options menu", "Dictate"), ("Send the message", "Add city"), ("I enter it into the city field", "Email input-email"),
                    ("I open the drag screen using the tab bar at the bottom", "Menu")])
  func doesNotFit(_ step: String, _ name: String) { #expect(!TargetCheck.fits(step: step, name: name)) }

  @Test func aPickThatDoesNotFitIsNotOnScreen() {
    func ask(_ step: String, _ r: TreeResponse) -> StepIntent {
      let tree = UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: [
        UIElement(ref: "e1", role: "textField", label: "Email", frame: Rect(x: 0, y: 0, width: 9, height: 9)),
        UIElement(ref: "e2", role: "button", label: "Continue", frame: Rect(x: 0, y: 20, width: 9, height: 9))], capturedAtMs: 0, captureMs: 0)
      let s = PlaybookStep(keyword: .when, effectiveKeyword: .when, text: step, line: 1)
      return intent(from: r, StepContext(step: s, scenario: "", meta: PlaybookMeta(id: "x"), tree: tree))
    }
    func acts(_ i: StepIntent) -> Bool { if case .act = i { return true }; return false }
    #expect(acts(ask("I put Ann in the email box", TreeResponse(action: "type", ref: "e1", text: "Ann"))))
    #expect(!acts(ask("I put Ann in the first name box", TreeResponse(action: "type", ref: "e1", text: "Ann"))))
    // The typed text is no evidence for the field.
    #expect(!acts(ask("I enter \"my email\" into the city field", TreeResponse(action: "type", ref: "e1", text: "my email"))))
    #expect(!acts(ask("I open the cart", TreeResponse(action: "tap", ref: "e2"))))
  }
}
