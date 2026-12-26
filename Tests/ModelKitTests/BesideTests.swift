import Foundation
import Testing
import UnderstudyCore
@testable import ModelKit

private func el(_ ref: String, _ role: String, _ label: String?, x: Double = 20, y: Double, w: Double = 100, h: Double = 20,
                id: String? = nil, children: [String] = []) -> UIElement {
  UIElement(ref: ref, role: role, label: label, identifier: id, frame: Rect(x: x, y: y, width: w, height: h), children: children)
}
private func besideTree(_ e: [UIElement]) -> UITree { UITree(platform: .ios, screenSize: Point(x: 400, y: 800), elements: e, capturedAtMs: 0, captureMs: 0) }
private func add(_ ref: String, y: Double, x: Double = 350, role: String = "image") -> UIElement { el(ref, role, "Add", x: x, y: y + 4, w: 14, h: 14, id: "plus") }
private let rows = [el("f", "text", "Food", y: 100), add("af", y: 100), el("t", "text", "Transport", y: 150), add("at", y: 150),
                    el("r", "text", "Rent", y: 200), add("ar", y: 200)]
private func picked(_ text: String, _ e: [UIElement]) -> String? {
  guard case let .act(a) = HeuristicDecider.intent(for: text, in: besideTree(e)) else { return nil }
  return a.first?.ref
}

@Test func theNeighbourSaysWhichControlIsMeant() {
  #expect(picked("I tap \"Add\" next to \"Food\"", rows) == "af")
  #expect(picked("I tap \"Add\" next to \"Rent\"", rows) == "ar")
  #expect(picked("I tap the \"Add\" button next to \"Transport\".", rows) == "at")
  #expect(picked("I tap \"Add\" next to \"food\"", rows) == "af")
  #expect(picked("I tap \"Add\"", rows) == nil)
  #expect(HeuristicDecider.beside("I tap \"Add\"") == nil)
}

@Test func aNeighbourThatDoesNotSayWhichIsRefused() {
  // Y gone, with a single X left elsewhere: never that one.
  #expect(picked("I tap \"Add\" next to \"Food\"", [el("t", "text", "Transport", y: 150), add("at", y: 150)]) == nil)
  // Y twice.
  #expect(picked("I tap \"Add\" next to \"Food\"", rows + [el("f2", "text", "Food", y: 400)]) == nil)
  // Y only part of a longer name.
  #expect(picked("I tap \"Add\" next to \"Trans\"", rows) == nil)
  // Two X in Y's row.
  #expect(picked("I tap \"Add\" next to \"Food\"", rows + [add("af2", y: 100, x: 300)]) == nil)
  // A tall Y that spans several rows.
  #expect(picked("I tap \"Add\" next to \"Food\"", [el("f", "text", "Food", y: 100, h: 150), add("af", y: 100), add("at", y: 150)]) == nil)
  // Y's row lost its X: not the one of the row below.
  #expect(picked("I tap \"Add\" next to \"Food\"", [rows[0], rows[2], rows[3]]) == nil)
  // The name itself is no neighbour.
  #expect(picked("I tap \"Add\" next to \"Add\"", [add("a", y: 100)]) == nil)
}

@Test func aControlInTheNeighboursOwnContainer() {
  let card = [el("c", "other", nil, y: 90, w: 180, h: 120, children: ["f", "a"]), el("f", "text", "Food", y: 100), add("a", y: 160, x: 40, role: "button"),
              el("c2", "other", nil, x: 210, y: 90, w: 180, h: 120, children: ["t", "a2"]), el("t", "text", "Transport", x: 220, y: 100),
              add("a2", y: 160, x: 240, role: "button")]
  #expect(picked("I tap \"Add\" next to \"Food\"", card) == "a")
  #expect(picked("I tap \"Add\" next to \"Transport\"", card) == "a2")
  // The whole screen is no container.
  #expect(picked("I tap \"Add\" next to \"Food\"", [el("root", "other", nil, x: 0, y: 0, w: 400, h: 800, children: ["f", "a"]),
                                                   el("f", "text", "Food", y: 100), add("a", y: 300)]) == nil)
  // A list whose one control left stands in another row, beside that row's name.
  #expect(picked("I tap \"Add\" next to \"Food\"", [el("list", "other", nil, y: 90, w: 380, h: 200, children: ["f", "t", "a"]),
                                                   el("f", "text", "Food", y: 100), el("t", "text", "Transport", y: 160), add("a", y: 160)]) == nil)
  // Two in the container.
  #expect(picked("I tap \"Add\" next to \"Food\"", [el("c", "other", nil, y: 90, w: 180, h: 200, children: ["f", "a", "b"]),
                                                   el("f", "text", "Food", y: 100), add("a", y: 160), add("b", y: 220)]) == nil)
}

@Test func aRepeatedFieldIsNamedByWhatItsRowHolds() {
  func field(_ ref: String, _ label: String?, _ value: String?, x: Double, y: Double) -> UIElement {
    UIElement(ref: ref, role: "textField", label: label, value: value, frame: Rect(x: x, y: y, width: 160, height: 24))
  }
  let form = [field("n1", nil, "Saffron", x: 32, y: 750), field("a1", "200g", nil, x: 205, y: 750),
              field("n2", "Spaghetti", nil, x: 32, y: 700), field("a2", "200g", nil, x: 205, y: 700)]
  #expect(picked("I enter \"3g\" into the \"200g\" field", form) == nil)
  #expect(picked("I enter \"3g\" into the \"200g\" field next to \"Saffron\"", form) == "a1")
  #expect(picked("I type \"3g\" in \"200g\" next to \"Spaghetti\"", form) == "a2")
  #expect(picked("I enter \"3g\" into the \"200g\" field next to \"Salt\"", form) == nil)
}
