// Finds the element a planned action means in a given tree, and builds re-usable locators for decision memory.
import CryptoKit
import Foundation
import UnderstudyCore

/// What memory stores about an element. Never a ref: refs are only valid inside one snapshot. Never a position in a
/// list either: after a reorder that is another item.
public struct Locator: Codable, Hashable, Sendable {
  public var identifier: String?
  public var label: String?        // checked along with the identifier: the same id on another label is another target
  public var role: String
  /// Several elements look like this one (or it has no name): a digest of the texts around it, which say whose it is.
  public var context: String?
  /// True if nothing on the screen told it apart from the others.
  public var ambiguous: Bool?

  public init(identifier: String? = nil, label: String? = nil, role: String, context: String? = nil, ambiguous: Bool? = nil) {
    self.identifier = identifier; self.label = label; self.role = role; self.context = context; self.ambiguous = ambiguous
  }
  public var summary: String {
    if let i = identifier { return "id=\(i)" }
    if let l = label { return "\(role) \"\(l)\"" }
    return role
  }
  /// True if this locator names something (as opposed to "the text field below Email").
  var isNamed: Bool { identifier != nil || label != nil }
  var isReplayable: Bool { ambiguous != true }
}

public enum ElementResolver {
  static let hittableRoles: Set<String> = ["button", "cell", "tab", "textField", "secureTextField", "switch", "link"]
  static let textRoles: Set<String> = ["textField", "secureTextField"]

  /// ref → identifier → exact label → case-insensitive label → whole-word contains.
  public static func resolve(_ a: PlannedAction, in tree: UITree) -> UIElement? {
    if let r = a.ref, let e = tree.element(normalisedRef(r)) { return e }
    let wantsText = a.kind == .type || a.kind == .clear
    for name in [a.identifier, a.label].compactMap({ $0 }).filter({ !$0.isEmpty }) {
      if let e = find(name, in: tree, wantsText: wantsText) { return e }
    }
    return nil
  }

  static func normalisedRef(_ r: String) -> String { r.hasPrefix("@") ? String(r.dropFirst()) : r }

  static func find(_ name: String, in tree: UITree, wantsText: Bool) -> UIElement? {
    let plain = ScreenText.spaces(name), lower = plain.lowercased()
    let tiers: [(UIElement) -> Bool] = [
      { $0.identifier == name },
      { $0.label == name },
      { $0.label.map(ScreenText.spaces) == plain },
      { $0.label.map(ScreenText.spaces)?.lowercased() == lower || $0.identifier?.lowercased() == lower },
      { containsWords($0.label, lower) || containsWords($0.identifier, lower) },
    ]
    for tier in tiers {
      let hits = tree.elements.filter(tier)
      if let best = best(of: hits, in: tree, wantsText: wantsText) { return best }
    }
    return nil
  }

  /// "OK" must not match "Book", so a partial match has to start and end on word boundaries.
  static func containsWords(_ haystack: String?, _ needle: String) -> Bool {
    guard let h = haystack.map(ScreenText.spaces)?.lowercased(), !needle.isEmpty else { return false }
    var from = h.startIndex
    while let r = h.range(of: needle, range: from..<h.endIndex) {
      let before = r.lowerBound == h.startIndex || !h[h.index(before: r.lowerBound)].isLetterOrDigit
      let after = r.upperBound == h.endIndex || !h[r.upperBound].isLetterOrDigit
      if before && after { return true }
      from = h.index(after: r.lowerBound)
    }
    return false
  }

  private static func best(of hits: [UIElement], in tree: UITree, wantsText: Bool) -> UIElement? {
    func score(_ e: UIElement) -> Int {
      var s = 0
      if wantsText, textRoles.contains(e.role) { s += 100 }
      if hittableRoles.contains(e.role) { s += 40 }
      if e.enabled { s += 20 }
      if isOnScreen(e, tree) { s += 10 }
      if e.role == "other" { s -= 5 }
      return s
    }
    // Highest score; then the tightest name; then document order.
    return hits.enumerated().max { a, b in
      let (x, y) = (score(a.element), score(b.element))
      if x != y { return x < y }
      let (lx, ly) = (a.element.label?.count ?? .max, b.element.label?.count ?? .max)
      if lx != ly { return lx > ly }
      return a.offset > b.offset
    }?.element
  }

  static func isOnScreen(_ e: UIElement, _ tree: UITree) -> Bool {
    e.frame.width > 0 && e.frame.height > 0
      && e.frame.midX >= 0 && e.frame.midX <= tree.screenSize.x && e.frame.midY >= 0 && e.frame.midY <= tree.screenSize.y
  }

  /// The smallest interactive element under a point: turns a vision hit into something pressable and replayable.
  static func element(at p: Point, in tree: UITree) -> UIElement? {
    let screenArea = max(tree.screenSize.x * tree.screenSize.y, 1)
    return tree.elements
      .filter { hittableRoles.contains($0.role) && $0.enabled && $0.frame.contains(p) && $0.frame.width * $0.frame.height < screenArea * 0.5 }
      .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
  }

  /// What the smallest named element under a point is called.
  static func name(at p: Point, in tree: UITree) -> String? {
    let area = { (e: UIElement) in e.frame.width * e.frame.height }
    return tree.elements.filter { $0.frame.contains(p) && area($0) < max(tree.screenSize.x * tree.screenSize.y, 1) * 0.5 && !(($0.label ?? "") + ($0.identifier ?? "")).isEmpty }
      .min { area($0) < area($1) }.map { [$0.label, $0.identifier].compactMap { $0 }.joined(separator: " ") }
  }
  static func shareAWord(_ a: String, _ b: String) -> Bool {
    func words(_ t: String) -> Set<String> { Set(t.lowercased().split { !$0.isLetterOrDigit }.map(String.init)) }
    let (x, y) = (words(a), words(b))
    return x.isEmpty || y.isEmpty || !x.isDisjoint(with: y)      // an icon glyph has no words to compare
  }

  // MARK: Locators

  static func locator(for e: UIElement, in tree: UITree) -> Locator {
    func some(_ t: String?) -> String? { t.flatMap { $0.isEmpty ? nil : $0 } }
    var loc = Locator(identifier: some(e.identifier), label: some(e.label), role: e.role)
    let same = matches(loc, in: tree)
    if same.count > 1 || !loc.isNamed {
      loc.context = surroundings(of: same, in: tree)[e.ref]
      if loc.context == nil { loc.ambiguous = true }
    }
    return loc
  }

  static func matches(_ l: Locator, in tree: UITree) -> [UIElement] {
    tree.elements.filter { e in
      guard e.role == l.role else { return false }
      return !l.isNamed || (e.identifier ?? "") == (l.identifier ?? "") && (e.label ?? "") == (l.label ?? "")
    }
  }

  /// For look-alikes such as the "Add" button of every row: the texts between one and the next, which are its row.
  /// Empty when those texts don't tell all of them apart, because then only the position would be left to go by.
  static func surroundings(of same: [UIElement], in tree: UITree) -> [String: String] {
    let refs = Set(same.map(\.ref))
    var gaps: [[String]] = [[]]         // before the first, between each two, after the last
    for e in tree.elements {
      if refs.contains(e.ref) { gaps.append([]); continue }
      let texts = [e.identifier, e.label, e.value].map { $0 ?? "" }
      if texts.contains(where: { !$0.isEmpty }) { gaps[gaps.count - 1].append(([e.role] + texts).joined(separator: "\u{1F}")) }
    }
    guard gaps.count == same.count + 1 else { return [:] }
    // The outer gaps also hold the rest of the screen. A title must not make the first of three equal rows look special.
    var before = Array(gaps.dropLast()), after = Array(gaps.dropFirst())
    if same.count > 1 {
      before[0] = before[0].suffix(before[1].count)
      after[after.count - 1] = Array(after[after.count - 1].prefix(after[after.count - 2].count))
    }
    func tellApart(_ g: [[String]]) -> Bool { !g.contains([]) && Set(g).count == g.count }
    guard tellApart(before) || tellApart(after) else { return [:] }
    return Dictionary(uniqueKeysWithValues: same.enumerated().map { i, e in
      let text = [gaps[i], gaps[i + 1]].map { $0.joined(separator: "\u{1E}") }.joined(separator: "\u{1D}")
      return (e.ref, SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined())
    })
  }

  /// Strict on purpose: if the screen no longer has exactly the recorded situation, memory must miss, not guess.
  static func resolve(_ l: Locator, in tree: UITree) -> UIElement? {
    guard l.isReplayable else { return nil }
    var m = matches(l, in: tree)
    if let c = l.context { let around = surroundings(of: m, in: tree); m = m.filter { around[$0.ref] == c } }
    return m.count == 1 ? m[0] : nil
  }
}

extension Character { var isLetterOrDigit: Bool { isLetter || isNumber } }
