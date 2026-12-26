// `I tap "Add" next to "Food"`, `I enter "2" into the "Amount" field next to "Rice"`: which of the controls that share a name is meant. "Y" is found once by its whole name;
// the control is the one named "X" in Y's row, else in Y's own container. One, or none: never the nearest of several.
import Foundation
import UnderstudyCore

/// The parts of a step that names its neighbour.
public struct BesideStep: Equatable, Sendable {
  public init(target: String, kind: String? = nil, neighbour: String) { self.target = target; self.kind = kind; self.neighbour = neighbour }
  public var target: String
  public var kind: String?
  public var neighbour: String
}

extension HeuristicDecider {
  /// The step's parts, when it is a tap or an entry that says what it is next to.
  public static func beside(_ text: String) -> BesideStep? {
    switch StepParser.parse(text) {
    case let .tapBeside(target, kind, neighbour): return BesideStep(target: target, kind: kind, neighbour: neighbour)
    case let .typeBeside(_, field, neighbour): return BesideStep(target: field, kind: "field", neighbour: neighbour)
    default: return nil
    }
  }

  /// What to write beside `name` so that the step means `element`, when the name alone does not: a unique text of its row
  /// or card for which the rule picks exactly this element. Words come before values; the row's own text before the rest.
  public static func neighbour(of element: UIElement, named name: String, kind: String?, in tree: UITree,
                               writable: (String) -> Bool = { _ in true }) -> String? {
    let alike = named(name, among: tree.elements)
    guard alike.count > 1, !alike.allSatisfy({ sameThing($0, alike[0]) }),
          findTap(name, kind: kind, quoted: true, in: tree)?.ref != element.ref else { return nil }
    let texts = tree.elements.enumerated().compactMap { i, e -> (String, (Int, Int, Double, Int))? in
      guard e.ref != element.ref, let l = e.label, l.contains(where: \.isLetter), !l.contains("\""), !l.contains(where: \.isNewline),
            writable(l) else { return nil }
      return (l, (e.role == "text" ? 0 : 1, l.contains(where: \.isNumber) ? 1 : 0, e.frame.x, i))
    }
    return texts.sorted { $0.1 < $1.1 }.first { find(BesideStep(target: name, kind: kind, neighbour: $0.0), in: tree)?.ref == element.ref }?.0
  }

  /// The element the step means on this screen, or nil.
  public static func find(_ step: BesideStep, in tree: UITree) -> UIElement? {
    var neighbours = named(step.neighbour, among: tree.elements)
    // Beside a field that was filled before, the text in it is what a person reads there.
    if neighbours.isEmpty {
      neighbours = tree.elements.filter { $0.role == "textField" && TextMatch.clean($0.value ?? "") == TextMatch.clean(step.neighbour) }
    }
    guard let y = one(of: neighbours), ElementMatching.isOnScreen(y, tree) else { return nil }
    let others = tree.elements.filter { e in !neighbours.contains { $0.ref == e.ref } }
    var hits = named(step.target, among: others)
    switch step.kind {
    case "switch": hits = hits.filter { $0.role == "switch" }
    case "field": hits = hits.filter { ElementMatching.inputRoles.contains($0.role) }
    case .some(let wanted):
      let exact = hits.filter { $0.role == wanted }
      hits = exact.isEmpty ? hits.filter { ["text", "image", "other"].contains($0.role) || wanted == "option" && ["button", "cell"].contains($0.role) } : exact
    case nil: break
    }
    let row = hits.filter { sameRow($0, y) }
    let found = row.isEmpty ? contained(hits, with: y, in: tree) : one(of: row)
    guard let x = found, ElementMatching.isOnScreen(x, tree) else { return nil }
    return x
  }

  /// By the whole name, label or identifier: exactly as written, and only when nothing is, in another case.
  private static func named(_ name: String, among elements: [UIElement]) -> [UIElement] {
    for form in [TextMatch.clean, TextMatch.fold] {
      let wanted = form(name)
      let hits = elements.filter { e in [e.label, e.identifier].contains { $0.map(form) == wanted } }
      if !hits.isEmpty { return hits }
    }
    return []
  }

  /// The element, when all the hits are one thing on screen (a button and the text inside it).
  private static func one(of hits: [UIElement]) -> UIElement? {
    guard let first = hits.first, hits.allSatisfy({ sameThing($0, first) }) else { return nil }
    return hits.first { ElementMatching.tappableRoles.contains($0.role) } ?? first
  }
  private static func sameThing(_ a: UIElement, _ b: UIElement) -> Bool {
    a.frame.contains(Point(x: b.frame.midX, y: b.frame.midY)) && b.frame.contains(Point(x: a.frame.midX, y: a.frame.midY))
  }

  /// One's vertical middle lies inside the other's height.
  private static func sameRow(_ a: UIElement, _ b: UIElement) -> Bool {
    func holds(_ r: Rect, _ y: Double) -> Bool { y >= r.y && y <= r.y + r.height }
    return a.frame.height > 0 && b.frame.height > 0 && (holds(a.frame, b.frame.midY) || holds(b.frame, a.frame.midY))
  }

  /// Nothing in Y's row: the one hit in the container Y sits in directly, as a button under a card's title. The whole
  /// screen is no such container, and another named thing of it beside the control says it belongs to that row instead.
  private static func contained(_ hits: [UIElement], with y: UIElement, in tree: UITree) -> UIElement? {
    func area(_ e: UIElement) -> Double { e.frame.width * e.frame.height }
    guard let box = tree.elements.filter({ $0.children.contains(y.ref) }).min(by: { area($0) < area($1) }),
          area(box) < tree.screenSize.x * tree.screenSize.y / 2 else { return nil }
    var inside: Set<String> = [], left = box.children
    while let ref = left.popLast() {
      guard inside.insert(ref).inserted, let e = tree.element(ref) else { continue }
      left += e.children
    }
    guard let x = one(of: hits.filter { inside.contains($0.ref) }) else { return nil }
    let alone = !tree.elements.contains { e in
      inside.contains(e.ref) && e.ref != y.ref && !sameThing(e, x) && e.children.isEmpty
        && !((e.label ?? "") + (e.value ?? "")).isEmpty && sameRow(e, x)
    }
    return alone ? x : nil
  }
}
