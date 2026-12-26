import Foundation
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct PhoneNumberTests {
  @Test(arguments: [
    "5551234", "555-1234", "555 1234", "555.1234", "+971 50 123 4567", "+9715012345 67", "(555) 123-4567", "+1 (555) 123.4567",
    "01.23.45.67.89", "020/7946/0958", "555\u{2011}123\u{2011}4567", "0501\u{00A0}234\u{202F}567", "800,1234",
    "Call us on 050 123 4567 today", "Support: +44 20 7946 0958, 9:00 to 17:00", "Order 12345678", "tel 06 12 34 56.78",
    "555 123 4567.", "12.05.2026 555", "99.99.2026 1", "1234567", "Sun 050-1234567 at 3:27 PM", "AED 1000000",
  ])
  func stillBlocked(label: String) {
    #expect(TouchRules.holdsPhoneNumber(label), "\(label)")
    #expect(TouchRules.leadsOutside(UIElement(ref: "e1", role: "button", label: label, frame: Rect(x: 0, y: 0, width: 10, height: 10))) != nil)
  }

  @Test(arguments: [
    "Expense, AED 12.00, Transaction Category: No Category, Transaction made at 3:16 PM", "Total 1,234,567.00", "1 234 567,50 €",
    "1.234.567,50", "Added 2026-12-23 15:27", "Due 23/12/2026", "Due 23.12.2026 at 15:27:05", "3 items, AED 40.50, 27 Dec, 10:02 AM",
    "Balance 123456.78", "Room 204, floor 3, 12 guests",
  ])
  func timesDatesAndAmountsAreNotNumbersToCall(label: String) {
    #expect(!TouchRules.holdsPhoneNumber(label), "\(label)")
  }
}
