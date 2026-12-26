// Icons without a name in the bars of a screen. Places as recorded from FSNotes on iPhone-17, iOS 27.3.
import Foundation
import Testing
import UnderstudyCore
@testable import Engine
@testable import ModelKit

private func el(_ ref: String, _ role: String, _ label: String?, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> UIElement {
  UIElement(ref: ref, role: role, label: label, identifier: nil, frame: Rect(x: x, y: y, width: w, height: h))
}
private func barScreen(_ e: [UIElement]) -> UITree { UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: e, capturedAtMs: 0, captureMs: 0) }
private let list = [el("e1", "other", "Notes", 0, 62, 402, 54), el("b1", "button", nil, 24, 73.3, 28, 21.3), el("b2", "button", nil, 77.3, 71, 26, 26),
                    el("b3", "button", nil, 352, 72.3, 23.3, 23.3), el("e3", "textField", "Search or create", 28, 808, 286, 28),
                    el("e4", "button", nil, 337.3, 809.3, 25.3, 25.3)]

@Suite struct UnnamedButtonTests {
  private func offered(_ t: UITree) -> [String] { ScreenNames.controls(t).filter { $0.role == "button" }.compactMap(\.label) }
  private func tapped(_ name: String, _ t: UITree) -> String? {
    guard case .act(let a) = HeuristicDecider.intent(for: "I tap \"\(name)\"", in: t) else { return nil }
    return a.first?.ref
  }

  @Test func theyAreOfferedByTheirPlaceAndAStepFindsThemAgain() {
    let t = barScreen(list)
    #expect(offered(t) == ["unnamed button, top left, 1 of 2", "unnamed button, top left, 2 of 2", "unnamed button, top right", "unnamed button, bottom right"])
    #expect(tapped("unnamed button, top left, 2 of 2", t) == "b2")
    #expect(tapped("unnamed button, bottom right", t) == "e4")
    #expect(tapped("unnamed button, top right", t) == "b3")
  }

  @Test func anotherNumberOfThemIsAnotherScreen() {
    let one = barScreen(list.filter { $0.ref != "b1" })
    #expect(tapped("unnamed button, top left, 1 of 2", one) == nil)
    #expect(tapped("unnamed button, top left, 2 of 2", one) == nil)
    #expect(tapped("unnamed button, top middle", one) == nil)
    #expect(tapped("unnamed button", barScreen(list)) == nil)
  }

  @Test func whatHasANameOrStandsInAListIsLeftAsItIs() {
    let t = barScreen([el("a", "button", "Edit", 20, 70, 40, 24), el("b", "button", nil, 22, 72, 36, 20),        // a part of Edit
                    el("c", "button", nil, 340, 70, 40, 24), el("d", "text", "Save", 345, 74, 30, 16),           // says Save inside
                    el("e", "button", nil, 340, 400, 24, 24), el("f", "button", nil, 340, 460, 24, 24),          // in a list
                    el("g", "button", nil, 0, 0, 402, 120)])                                                  // a backdrop
    #expect(offered(t) == ["Edit"])
  }

  @Test func noneIsOfferedWhereMoneyIsAskedFor() {
    #expect(offered(barScreen(list + [el("p", "button", "Pay AED 20", 20, 600, 300, 44)])) == ["Pay AED 20"])
    #expect(offered(barScreen(list + [el("p", "textField", "Card number", 20, 300, 300, 44)])).isEmpty)
  }

}
