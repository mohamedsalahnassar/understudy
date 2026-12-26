import Foundation
import Testing
import UnderstudyCore
@testable import Engine

/// What the recheck on seen apps showed, each with what must still be refused.
@Suite struct RecheckFixTests {
  private func el(_ role: String, _ label: String?, id: String? = nil, value: String? = nil) -> UIElement {
    UIElement(ref: "?", role: role, label: label, identifier: id, value: value, frame: Rect(x: 20, y: 0, width: 300, height: 40))
  }
  private func tree(_ elements: [UIElement]) -> UITree {
    UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: elements.enumerated().map { i, e in
      var e = e; e.ref = "e\(i + 1)"; e.frame.y = 60 + Double(i) * 50; return e
    }, capturedAtMs: 0, captureMs: 0)
  }

  @Test func aLoyaltyCardsIdIsNoPaymentDetail() {
    for name in ["Enter the ID number or text on your card", "Card ID", "Loyalty card number", "Library card"] {
      let f = el("textField", name)
      #expect(!InputFields.isPayment(f, in: tree([el("text", "Add a card"), f])), "\(name)")
      #expect(InputFields.isPayment(f), "without the screen it stays refused")
    }
  }

  @Test func paymentFieldsStayRefusedWhateverElseTheySay() {
    for name in ["Card number", "Card", "Name on card", "CVV", "Credit card ID", "Debit card member number", "IBAN", "Card expiry", "Gift card number", "Security code"] {
      let f = el("textField", name)
      #expect(InputFields.isPayment(f, in: tree([el("text", "Add a card"), f])), "\(name)")
    }
    let f = el("textField", "Card ID")
    for other in ["CVV", "Pay AED 20", "Expiration date", "Checkout", "Billing address", "Security code"] {
      #expect(InputFields.isPayment(f, in: tree([f, el("text", other)])), "\(other)")
    }
    #expect(InputFields.isPayment(f, in: tree([f, el("textField", nil, id: "cvv")])))
  }

  @Test func theListTellsEmptyFieldsAndTwinsApart() {
    let lines = ScreenNames.list([el("textField", "Name"), el("textField", "Note", value: "x"), el("secureTextField", "Password"),
                                   el("button", "Add"), el("button", "Add"), el("button", "Add", id: "add-food"), el("button", "Done"), el("text", "Done")], beside: { _ in nil })
    #expect(lines[0].hasSuffix("\"Name\" empty"))
    #expect(!lines[1].contains("empty") && !lines[2].contains("empty"))
    #expect(lines[3].contains("one of 3") && lines[4].contains("one of 3") && !lines[5].contains("one of"))
    #expect(!lines[6].contains("one of") && !lines[7].contains("one of"))
  }
}
