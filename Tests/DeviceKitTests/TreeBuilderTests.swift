import Testing
import UnderstudyCore
@testable import DeviceKit

private func tree(_ elements: [UIElement]) -> UITree {
  UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: elements, capturedAtMs: 0, captureMs: 0)
}
private func element(_ ref: String, _ role: String, _ label: String?, id: String? = nil, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> UIElement {
  UIElement(ref: ref, role: role, label: label, identifier: id, frame: Rect(x: x, y: y, width: w, height: h))
}

@Suite struct TreeBuilderTests {
  @Test func offScreenElementsAreLeftOut() {
    let seen = TreeBuilder.visible([element("e1", "text", "above", 0, -50, 100, 20), element("e2", "text", "here", 0, 100, 100, 20),
                                    element("e3", "text", "below", 0, 874, 100, 20), element("e4", "text", "next card", 402, 100, 100, 20)],
                                   screen: Point(x: 402, y: 874))
    #expect(seen.map(\.label) == ["here"])
  }
  @Test func keyboardKeysAreLeftOut() {
    let seen = TreeBuilder.withoutKeyboard([element("e1", "textField", "Email", 0, 100, 300, 40), element("e2", "other", nil, 0, 540, 402, 334),
                                            element("e3", "button", "space", id: "space", 100, 750, 200, 45), element("e4", "button", "delete", id: "delete", 350, 700, 45, 45)])
    #expect(seen.map(\.ref) == ["e1"])
  }
  @Test func spinnersAreBusy() {
    var spinner = element("e1", "other", "In progress", 180, 400, 37, 37); spinner.value = "1"
    #expect(TreeBuilder.isBusyIndicator(spinner))
    spinner.value = "0"; #expect(!TreeBuilder.isBusyIndicator(spinner))
  }
}
