import Foundation
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct FieldNameRulesTests {
  @Test func derivedNamesReachThePasswordPaymentAndMaskingRules() {
    func screen(_ caption: String, role: String = "textField") -> UITree {
      let field = UIElement(ref: "e2", role: role, value: "s3cret-pw-41", frame: Rect(x: 20, y: 145, width: 300, height: 40))
      return UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: [
        UIElement(ref: "e1", role: "text", label: caption, frame: Rect(x: 20, y: 100, width: 300, height: 40)), field,
      ], capturedAtMs: 0, captureMs: 0)
    }
    let card = FieldNames.naming(screen("Card number")).elements[1]
    #expect(InputFields.isPayment(card))
    let secure = FieldNames.naming(screen("Password", role: "secureTextField")).elements[1]
    #expect(secure.role == "secureTextField" && secure.label == "Password")
    // A secret typed into a field known by a derived name is still painted over.
    let mask = ScreenMask(secrets: [])
    let named = FieldNames.naming(screen("Access key"))
    let key = ElementKey(named.elements[1])
    #expect(mask.covered(named, typed: [key]) == [named.elements[1].frame])
  }
}
