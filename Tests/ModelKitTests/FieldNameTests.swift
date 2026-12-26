import Foundation
import Testing
import UnderstudyCore
@testable import ModelKit

private func el(_ ref: String, _ role: String, _ x: Double, _ y: Double, _ w: Double = 300, _ h: Double = 40,
                label: String? = nil, id: String? = nil, value: String? = nil, children: [String] = []) -> UIElement {
  UIElement(ref: ref, role: role, label: label, identifier: id, value: value, frame: Rect(x: x, y: y, width: w, height: h), children: children)
}
private func window(_ elements: [UIElement]) -> UITree {
  UITree(platform: .android, screenSize: Point(x: 411, y: 915), elements: elements, capturedAtMs: 0, captureMs: 0)
}

@Suite struct FieldNameTests {
  /// An Android dialog: a title, and a container with a sentence above an input that has no name.
  private let dialog = window([
    el("e1", "text", 58, 391, 220, 24, label: "Add a card with no barcode", id: "alertTitle"),
    el("e2", "other", 34, 415, 342, 88, id: "custom", children: ["e3", "e4"]),
    el("e3", "text", 58, 427, 294, 19, label: "Enter the ID number or text on your card"),
    el("e4", "textField", 58, 458, 294, 45),
    el("e5", "button", 212, 517, 68, 48, label: "Cancel"),
  ])

  @Test func theTextAboveInTheSameContainerNamesAFieldAndReplayFindsIt() {
    let name = "Enter the ID number or text on your card"
    #expect(FieldNames.derived(dialog) == ["e4": name])
    #expect(FieldNames.field(named: name.uppercased(), in: dialog)?.ref == "e4")
    #expect(HeuristicDecider.findInput(name, in: dialog)?.ref == "e4")
    let check = Assertion(kind: .textContains, target: name, expected: "4711", statement: "the \"\(name)\" field should contain \"4711\"")
    var filled = dialog
    filled.elements[3].value = "4711"
    #expect(DeterministicAssertions.check(check, tree: filled)?.passed == true)
    #expect(FieldNames.derived(filled)["e4"] == name, "what the field holds changes nothing")
  }

  @Test func aLabelOrIdentifierAlwaysWins() {
    for named in [el("e4", "textField", 58, 458, 294, 45, label: "Card ID"), el("e4", "textField", 58, 458, 294, 45, id: "card_id")] {
      var t = dialog
      t.elements[3] = named
      #expect(FieldNames.derived(t).isEmpty)
      #expect(FieldNames.naming(t).elements[3].label == named.label)
    }
    // A real field of that name is the one a step means, not the unnamed one below the same words.
    var t = dialog
    t.elements.append(el("e6", "textField", 58, 600, label: "Enter the ID number or text on your card"))
    #expect(HeuristicDecider.findInput("Enter the ID number or text on your card", in: t)?.ref == "e6")
    #expect(FieldNames.derived(t).isEmpty, "a name another field already has is no name")
  }

  @Test func aNameTwoFieldsWouldShareNamesNeither() {
    let t = window([el("e1", "text", 20, 100, label: "Amount"), el("e2", "textField", 20, 145), el("e3", "text", 20, 300, label: "Amount"), el("e4", "textField", 20, 345)])
    #expect(FieldNames.derived(t).isEmpty)
    #expect(HeuristicDecider.findInput("Amount", in: t) == nil)
  }

  @Test func aNameNeverComesFromWhatTheFieldHoldsNorFromPastAnotherField() {
    // A preview above the field and a text drawn inside it repeat what it holds.
    let echo = window([el("e1", "text", 20, 100, label: "Hello Ada"), el("e2", "textField", 20, 145, value: "Ada"),
                     el("e3", "text", 25, 150, 100, 20, label: "Ada"), el("e4", "textField", 20, 300, label: "Other")])
    #expect(FieldNames.derived(echo) == ["e2": FieldNames.onlyUnnamed])
    // The text belongs to the field between; the lower one gets nothing.
    let between = window([el("e1", "text", 20, 100, 300, 20, label: "Name"), el("e2", "textField", 20, 122, 300, 20, label: "First"),
                        el("e3", "textField", 20, 146)])
    #expect(FieldNames.derived(between) == ["e3": FieldNames.onlyUnnamed])
    // Too far above, and no other rule applies.
    let far = window([el("e1", "text", 20, 100, label: "Settings"), el("e2", "textField", 20, 600), el("e3", "textField", 20, 700, label: "Other")])
    #expect(FieldNames.derived(far) == ["e2": FieldNames.onlyUnnamed])
    #expect(HeuristicDecider.findInput("unnamed text field", in: far)?.ref == "e2")
    #expect(HeuristicDecider.findInput("Settings", in: far) == nil)
  }

  @Test func aTextBesideThenATitleThenBeingTheOnlyField() {
    let beside = window([el("e1", "text", 20, 100, 60, label: "Email"), el("e2", "textField", 90, 100), el("e3", "textField", 20, 300, label: "Other")])
    #expect(FieldNames.derived(beside) == ["e2": "Email"])
    let titled = window([el("e1", "text", 60, 300, 200, 24, label: "Rename list"), el("e2", "textField", 60, 400),
                       el("e3", "button", 200, 460, 60, label: "OK")])
    #expect(FieldNames.derived(titled) == ["e2": "Rename list"])
    let alone = window([el("e1", "textView", 0, 100, 411, 700)])
    #expect(FieldNames.derived(alone) == ["e1": FieldNames.onlyField])
    #expect(HeuristicDecider.findInput("text field", in: alone)?.ref == "e1")
    #expect(FieldNames.derived(window([el("e1", "textField", 20, 100), el("e2", "textField", 20, 300)])).isEmpty)
  }
}
