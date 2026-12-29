// L3 without a model: literal checks against the tree. nil means "can't tell from the tree, ask the judge".
// A failed verdict is real: the engine re-reads the screen for a short window and then fails the step.
import Foundation
import UnderstudyCore

public enum DeterministicAssertions {
  public static func check(_ a: Assertion, tree: UITree) -> Verdict? {
    // An empty capture proves nothing either way.
    guard tree.elements.contains(where: { !texts($0).isEmpty }) else { return nil }
    switch a.kind {
    case .visible, .notVisible:
      guard let target = a.target ?? a.expected, !TextMatch.clean(target).isEmpty else { return nil }
      return visibility(target, wanted: a.kind == .visible, tree)
    case .textContains, .textEquals:
      guard let field = a.target, let expected = a.expected else { return nil }
      return text(of: field, expected: expected, exact: a.kind == .textEquals, statement: a.statement, tree)
    case .screen:
      guard let name = a.target, !name.isEmpty else { return nil }
      return screen(name, tree)
    case .freeform:
      return ClaimCheck.run(a.statement, tree)
    }
  }

  private static func isInput(_ e: UIElement) -> Bool { ElementMatching.inputRoles.contains(e.role) }
  private static func texts(_ e: UIElement) -> [String] {
    [e.label, e.value, e.identifier].compactMap { $0 }.filter { !$0.isEmpty }
  }
  /// What the element holds. The label of an input is its name or placeholder, never its content.
  private static func contents(_ e: UIElement) -> [String] {
    [e.value, isInput(e) ? nil : e.label].compactMap { $0 }.filter { !TextMatch.clean($0).isEmpty }
  }

  /// For whoever reads the report: "Paid" was found, but in which text?
  private static func inside(_ text: String, _ target: String) -> String {
    TextMatch.fold(text) == TextMatch.fold(target) ? "" : ", in \"\(TextMatch.clean(text).prefix(80))\""
  }
  /// `button-LOGIN`, `cart_total`, `cartTotal`: nobody would write that for a text on the screen.
  private static func readsLikeAnIdentifier(_ s: String) -> Bool { s.range(of: #"^\S*(?:\w[-_./:]\w|[a-z][A-Z])\S*$"#, options: .regularExpression) != nil }

  private static func yes(_ reason: String) -> Verdict { Verdict(passed: true, confidence: 1, reason: reason) }
  private static func no(_ reason: String) -> Verdict { Verdict(passed: false, confidence: 1, reason: reason) }

  private static func visibility(_ target: String, wanted: Bool, _ tree: UITree) -> Verdict? {
    let shown = tree.elements.filter { ElementMatching.isOnScreen($0, tree) }
    if !wanted, let e = shown.first(where: { texts($0).contains { TextMatch.contains($0, target) } }) {
      return no("\"\(target)\" is on screen (@\(e.ref))")
    }
    // An identifier is a name, not a text: only all of it counts. What was typed into a field is checked with A3.
    func isNamed(_ e: UIElement) -> Bool { e.identifier.map { TextMatch.fold($0) == TextMatch.fold(target) } == true }
    func said(_ e: UIElement) -> [String] { [e.label, isInput(e) ? nil : e.value].compactMap { $0 }.filter { !TextMatch.clean($0).isEmpty } }
    if wanted {
      for e in shown { if let t = said(e).first(where: { TextMatch.affirms($0, target) }) { return yes("\"\(target)\" is on screen\(inside(t, target)) (@\(e.ref))") } }
      // Nobody sees an identifier. One that reads like a word may have been left behind when the text changed.
      if let e = shown.first(where: { isNamed($0) && (said($0).isEmpty || isInput($0) || readsLikeAnIdentifier(target)) }) { return yes("\"\(target)\" is on screen (@\(e.ref))") }
      if let t = shown.lazy.flatMap(said).first(where: { TextMatch.contains($0, target) }) {
        return no("the screen says \"\(t.prefix(80))\", which is the opposite of \"\(target)\"; if that is what you expect, write all of it")
      }
      if let e = shown.first(where: isNamed) {
        return no("\"\(target)\" is only the hidden identifier of an element that shows \"\((said(e).first ?? "").prefix(80))\"; check the text it shows")
      }
    }
    if wanted, let e = shown.first(where: { isInput($0) && TextMatch.contains($0.value ?? "", target) }) {
      let field = e.identifier ?? e.label ?? e.ref
      return no("\"\(target)\" is only the content of an input field (@\(e.ref)); to check the field, write: the \"\(field)\" field should contain \"\(target)\"")
    }
    // Nearly there: present off screen, split across elements, or differing only in spaces or punctuation.
    let offScreen = tree.elements.contains { texts($0).contains { TextMatch.contains($0, target) } && !ElementMatching.isOnScreen($0, tree) }
    let visible = shown.flatMap { [$0.label, isInput($0) && wanted ? nil : $0.value].compactMap { $0 } }
    if offScreen || (TextMatch.squash(target).count > 3 && TextMatch.spells(target, in: visible)) { return nil }
    return wanted ? no("\"\(target)\" is not on screen") : yes("\"\(target)\" is not on screen")
  }

  private static func text(of field: String, expected: String, exact: Bool, statement: String, _ tree: UITree) -> Verdict? {
    let visible = tree.elements.filter { ElementMatching.isOnScreen($0, tree) }
    let found = ElementMatching.best(field, in: visible)
    // `the "F" field should …` where no field is called F: the field may go by a name taken from the text around it.
    let derived = statement.contains("\" field should") && found?.hits.contains(where: isInput) != true
      ? FieldNames.field(named: field, in: tree) : nil
    guard let element = derived ?? found.flatMap({ ElementMatching.unique($0.hits, in: tree) }) else { return nil }
    var shown = contents(element)
    var queue = element.children, seen: Set<String> = [element.ref]
    while let ref = queue.popLast() {
      guard !seen.contains(ref), let child = tree.element(ref) else { continue }
      seen.insert(ref)
      shown += contents(child)
      queue += child.children
    }
    let actual = shown.first.map { "\"\($0)\"" } ?? "nothing"
    if TextMatch.clean(expected).isEmpty {
      return shown.isEmpty ? yes("\"\(field)\" is empty") : no("\"\(field)\" should be empty but shows \(actual)")
    }
    let holds = shown.contains { exact ? TextMatch.clean($0) == TextMatch.clean(expected) : TextMatch.affirms($0, expected) }
    // A password field only ever shows dots, so its text cannot be checked from the tree.
    if !holds, element.role == "secureTextField", element.value != nil { return nil }
    let verb = exact ? "be" : "contain"
    return holds ? yes("\"\(field)\" shows \(actual)") : no("\"\(field)\" should \(verb) \"\(expected)\" but shows \(actual)")
  }

  private static func screen(_ name: String, _ tree: UITree) -> Verdict? {
    let visible = tree.elements.filter { ElementMatching.isOnScreen($0, tree) }
    let wanted = TextMatch.squash(name)
    let marked = wanted.hasSuffix("screen") ? wanted : wanted + "screen"
    func names(_ e: UIElement) -> [String] { [e.identifier, e.label].compactMap { $0 }.map(TextMatch.squash) }
    if let e = visible.first(where: { names($0).contains(marked) }) { return yes("@\(e.ref) marks the \(name) screen") }
    // The app marks its screens and shows a different one: let the judge look rather than trust a same-named tab.
    if visible.contains(where: { $0.identifier.map { TextMatch.tokens($0).last == "screen" } == true }) { return nil }
    // A tab or button called "Forms" is present on every screen and says nothing about which one this is.
    if let e = visible.first(where: { !["tab", "button"].contains($0.role) && names($0).contains(wanted) }) {
      return yes("@\(e.ref) names the \(name) screen")
    }
    return nil
  }
}
