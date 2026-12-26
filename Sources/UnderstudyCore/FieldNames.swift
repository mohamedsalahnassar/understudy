// A name for an input field that has none of its own, taken from what is around it, and for a bar's button without one,
// from its place. An exploring agent is shown such a control by this name, and a step finds it by the same one. A real label or identifier always wins.
import Foundation

public enum FieldNames {
  public static let roles: Set<String> = ["textField", "secureTextField", "searchField", "textView"]
  /// The name of the only field of a screen, when nothing around it names it.
  public static let onlyField = "text field"
  /// The name of the only field without a name on a screen whose other fields have one.
  public static let onlyUnnamed = "unnamed text field"

  private static func some(_ s: String?) -> String? {
    let t = s?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return t.isEmpty ? nil : t
  }
  private static func isNamed(_ e: UIElement) -> Bool { some(e.label) != nil || some(e.identifier) != nil }
  private static func fold(_ s: String) -> String { ScreenText.spaces(s).lowercased() }

  // MARK: Buttons

  private static let place = "unnamed button, "
  /// Whether a name says only where a button is. Such a name is on no screen: it can never be a check.
  public static func isPlace(_ name: String) -> Bool { fold(name).hasPrefix(place) }

  /// A very low, wide strip in the lower half: the dots under pages, not a button a finger is meant for.
  public static func isStrip(_ e: UIElement, screen: Point) -> Bool {
    e.frame.height <= 20 && e.frame.width >= e.frame.height * 3 && e.frame.y > screen.y * 0.5
  }

  /// Buttons without a name in the bars at the top and bottom of the screen, called by their place: "unnamed button, top
  /// left, 1 of 2". The count is part of the name, so when one more or one less is there the name finds nothing. In
  /// between, lists grow and shrink, and a place would soon mean another button: those stay unnamed.
  static func places(_ tree: UITree) -> [String: String] {
    let size = tree.screenSize
    guard size.x > 0, size.y > 0 else { return [:] }
    let buttons = tree.elements.filter { $0.role == "button" && $0.frame.width >= 12 && $0.frame.height >= 12
      && $0.frame.width <= size.x / 3 && $0.frame.height <= size.y / 8 && !isStrip($0, screen: size) }
    func near(_ a: UIElement, _ b: UIElement) -> Bool { abs(a.frame.midX - b.frame.midX) < 8 && abs(a.frame.midY - b.frame.midY) < 8 }
    var groups: [String: [UIElement]] = [:]
    for (i, b) in buttons.enumerated() where !isNamed(b) {
      // The same button twice, or a part of a named one.
      if buttons.contains(where: { isNamed($0) && near($0, b) }) || buttons[..<i].contains(where: { near($0, b) }) { continue }
      // What it says inside itself is its name, and is on the screen for a step to use.
      if tree.elements.contains(where: { $0.role == "text" && some($0.label) != nil && b.frame.contains(Point(x: $0.frame.midX, y: $0.frame.midY)) }) { continue }
      let y = b.frame.midY / size.y, x = b.frame.midX / size.x
      guard y <= 0.15 || y >= 0.85 else { continue }
      groups[(y <= 0.15 ? "top " : "bottom ") + (x < 1 / 3.0 ? "left" : x > 2 / 3.0 ? "right" : "middle"), default: []].append(b)
    }
    var out: [String: String] = [:]
    for (zone, all) in groups {
      let row = all.sorted { ($0.frame.midX, $0.frame.midY) < ($1.frame.midX, $1.frame.midY) }
      for (i, b) in row.enumerated() { out[b.ref] = place + zone + (row.count > 1 ? ", \(i + 1) of \(row.count)" : "") }
    }
    return out
  }

  /// The button a place stands for.
  public static func button(named name: String, in tree: UITree) -> UIElement? {
    guard isPlace(name) else { return nil }
    let hits = places(tree).filter { fold($0.value) == fold(name) }
    return hits.count == 1 ? tree.element(hits.first!.key) : nil
  }

  // MARK: Fields

  /// Derived names by ref, for the unnamed fields whose name no other field of the screen shares.
  public static func derived(_ tree: UITree) -> [String: String] {
    let fields = tree.elements.filter { roles.contains($0.role) }
    var names: [String: String] = [:]
    let unnamed = fields.filter { !isNamed($0) }
    for f in unnamed {
      let inside = container(of: f, in: tree)
      if let n = nearest(f, among: texts(inside, for: f), fields: fields) ?? title(for: f, in: tree, fields: fields)
        ?? (unnamed.count == 1 ? (fields.count == 1 ? onlyField : onlyUnnamed) : nil) {
        names[f.ref] = n
      }
    }
    let taken = fields.flatMap { [some($0.label), some($0.identifier)].compactMap { $0 } }.map(fold)
    let counts = Dictionary(names.values.map { (fold($0), 1) }, uniquingKeysWith: +)
    return names.filter { counts[fold($0.value)] == 1 && !taken.contains(fold($0.value)) }
  }

  /// The tree with the derived names written as labels: for rules and masking, which read names. Never for a driver.
  public static func naming(_ tree: UITree) -> UITree {
    let names = derived(tree).merging(places(tree)) { a, _ in a }
    guard !names.isEmpty else { return tree }
    var t = tree
    for i in t.elements.indices { if let n = names[t.elements[i].ref] { t.elements[i].label = n } }
    return t
  }

  /// The one field a derived name stands for.
  public static func field(named name: String, in tree: UITree) -> UIElement? {
    let hits = derived(tree).filter { fold($0.value) == fold(name) }
    return hits.count == 1 ? tree.element(hits.first!.key) : nil
  }

  /// What the field's parent holds; the whole screen when the tree has no containers there.
  private static func container(of f: UIElement, in tree: UITree) -> [UIElement] {
    guard let parent = tree.elements.first(where: { $0.children.contains(f.ref) }) else { return tree.elements }
    var out: [UIElement] = [], queue = parent.children, seen = Set<String>()
    while let ref = queue.popLast() {
      guard seen.insert(ref).inserted, let e = tree.element(ref) else { continue }
      out.append(e)
      queue += e.children
    }
    return out
  }

  /// Texts that may name the field: short, steady, and no part of what the field holds or shows inside itself.
  private static func texts(_ elements: [UIElement], for f: UIElement) -> [(UIElement, String)] {
    let held = some(f.value).map(fold)
    return elements.compactMap { e in
      guard e.role == "text", let l = some(e.label), l.count <= 80, !l.contains("\""), !l.contains(where: \.isNewline),
            l.contains(where: \.isLetter), !ScreenText.hasClockTime(l),
            !f.frame.contains(Point(x: e.frame.midX, y: e.frame.midY)) else { return nil }
      if let held, fold(l) == held || (held.count >= 2 && fold(l).contains(held)) { return nil }
      return (e, l)
    }
  }

  private static func overlap(_ a: Double, _ al: Double, _ b: Double, _ bl: Double) -> Bool { a < b + bl && b < a + al }

  /// The closest text above the field or before it on its row, with no other field in between.
  private static func nearest(_ f: UIElement, among texts: [(UIElement, String)], fields: [UIElement]) -> String? {
    let r = f.frame, others = fields.filter { $0.ref != f.ref }.map(\.frame)
    var found: [(Double, String)] = []
    for (e, l) in texts {
      let t = e.frame
      let above = r.y - (t.y + t.height)
      if above >= -4, above <= max(48, r.height), overlap(t.x, t.width, r.x, r.width),
         !others.contains(where: { $0.midY > t.midY && $0.midY < r.y && overlap($0.x, $0.width, r.x, r.width) }) {
        found.append((max(above, 0), l))
        continue
      }
      let before = r.x - (t.x + t.width)
      if before >= -4, t.midY >= r.y, t.midY <= r.y + r.height,
         !others.contains(where: { $0.midX > t.midX && $0.midX < r.x && overlap($0.y, $0.height, r.y, r.height) }) {
        found.append((max(before, 0), l))
      }
    }
    guard let best = found.min(by: { $0.0 < $1.0 }), Set(found.filter { $0.0 == best.0 }.map(\.1)).count == 1 else { return nil }
    return best.1
  }

  /// A dialog's title: its first text, when everything on the screen sits in a box clearly smaller than the screen.
  private static func title(for f: UIElement, in tree: UITree, fields: [UIElement]) -> String? {
    let frames = tree.elements.map(\.frame).filter { $0.width > 0 && $0.height > 0 }
    guard let x = frames.map(\.x).min(), let y = frames.map(\.y).min(),
          let right = frames.map({ $0.x + $0.width }).max(), let bottom = frames.map({ $0.y + $0.height }).max(),
          x > 0, y > 0, right < tree.screenSize.x, bottom < tree.screenSize.y,
          right - x <= tree.screenSize.x * 0.9, bottom - y < tree.screenSize.y * 0.5,
          let first = texts(tree.elements, for: f).first, first.0.frame.y + first.0.frame.height <= f.frame.y,
          // A title above another field is not this one's name.
          !fields.contains(where: { $0.ref != f.ref && $0.frame.midY > first.0.frame.midY && $0.frame.midY < f.frame.y }) else { return nil }
    return first.1
  }
}
