// How a quoted target in a step ("Login", "email", "button-LOGIN") finds an element in the tree.
// The rules are the ones in skills/understudy-import/references/step-phrasebook.md: identifier, then label, then value;
// exact first, then case-insensitive, then loose ("email" finds "input-email").
import Foundation
import UnderstudyCore

enum TextMatch {
  /// Typographic quotes and odd spaces never matter to a user reading the screen.
  static func clean(_ s: String) -> String {
    var t = ScreenText.spaces(s)
    for (a, b) in [("\u{2019}", "'"), ("\u{2018}", "'"), ("\u{201C}", "\""), ("\u{201D}", "\""), ("\u{2026}", "...")] {
      t = t.replacingOccurrences(of: a, with: b)
    }
    return t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
  }

  static func fold(_ s: String) -> String { clean(s).lowercased() }

  /// Letters and digits only.
  static func squash(_ s: String) -> String { String(fold(s).filter { $0.isLetter || $0.isNumber }) }

  /// "input-email" / "inputEmail" / "button-LOGIN" -> words.
  static func tokens(_ s: String) -> [String] {
    var out: [String] = [], word = ""
    var previousLower = false
    for c in s {
      guard c.isLetter || c.isNumber else {
        if !word.isEmpty { out.append(word.lowercased()); word = "" }
        previousLower = false
        continue
      }
      if c.isUppercase, previousLower, !word.isEmpty { out.append(word.lowercased()); word = "" }
      word.append(c)
      previousLower = c.isLowercase || c.isNumber
    }
    if !word.isEmpty { out.append(word.lowercased()) }
    return out
  }

  /// Words that say what kind of widget something is, not which one.
  static let widgetWords: Set<String> = ["input", "field", "button", "btn", "textfield", "edittext", "tab"]

  static func loose(_ candidate: String, _ target: String) -> Bool {
    func core(_ s: String) -> String {
      let all = tokens(s)
      let named = all.filter { !widgetWords.contains($0) }
      return (named.isEmpty ? all : named).joined()
    }
    let t = core(target)
    return !t.isEmpty && core(candidate) == t
  }

  /// Containment on word boundaries: "Success" is not in "Unsuccessful", "ON" not in "Button", "50" not in "1.50".
  static func contains(_ haystack: String, _ needle: String) -> Bool { !places(of: needle, in: Array(fold(haystack))).isEmpty }

  private static func places(of needle: String, in h: [Character]) -> [Int] {
    let n = Array(fold(needle))
    guard let first = n.first, let last = n.last, n.count <= h.count else { return [] }
    return (0...(h.count - n.count)).filter { i in
      h[i..<(i + n.count)].elementsEqual(n) && !(isWordCharacter(first) && continues(h, before: i)) && !(isWordCharacter(last) && continues(h, after: i + n.count))
    }
  }

  /// `contains`, unless the text says the opposite: "Not paid" and "You are not logged in" don't show "paid" or "logged in".
  static func affirms(_ haystack: String, _ needle: String) -> Bool {
    // One label can hold several lines, and a "not" in one says nothing about the next. A needle may also run over two.
    let lines = haystack.split(whereSeparator: \.isNewline).map(String.init).filter { contains($0, needle) }
    return (lines.isEmpty ? [haystack] : lines).contains { line in
      let h = Array(fold(line))
      return places(of: needle, in: h).contains { !denied(h, at: $0) }
    }
  }
  /// A "not" up to three words before `i`, in the same part of the sentence: "has not yet been paid".
  private static func denied(_ h: [Character], at i: Int) -> Bool {
    let part = h[..<i].split(omittingEmptySubsequences: false) { ".,;:!?()|\u{2013}\u{2014}\u{2022}\u{00B7}".contains($0) }.last ?? []
    let words = part.split(separator: " ").suffix(3).map { String($0) }
    // "No 5" is a number.
    return words.contains { ($0 != "no" || !h[i].isNumber) && (negations.contains($0) || $0.hasSuffix("n't")) }
  }
  private static let negations: Set<String> = ["not", "no", "never", "cannot", "without", "nicht", "kein", "keine", "non", "pas", "n\u{00E3}o", "nunca",
                                               "\u{063A}\u{064A}\u{0631}", "\u{0644}\u{064A}\u{0633}", "\u{0644}\u{0645}", "\u{0644}\u{0646}"]

  /// The word or number at `i` starts further left: a letter or digit, a decimal separator, or a minus sign.
  private static func continues(_ h: [Character], before i: Int) -> Bool {
    guard i > 0 else { return false }
    if isWordCharacter(h[i - 1]) { return true }
    guard h[i].isNumber else { return false }
    if h[i - 1] == "." || h[i - 1] == "," { return i > 1 && h[i - 2].isNumber }
    return (h[i - 1] == "-" || h[i - 1] == "\u{2212}") && (i == 1 || !isWordCharacter(h[i - 2]))
  }
  private static func continues(_ h: [Character], after i: Int) -> Bool {
    guard i < h.count else { return false }
    if isWordCharacter(h[i]) { return true }
    return (h[i] == "." || h[i] == ",") && h[i - 1].isNumber && i + 1 < h.count && h[i + 1].isNumber
  }

  /// The target is there word by word, but spread over elements or with other spaces or punctuation.
  static func spells(_ target: String, in texts: [String]) -> Bool {
    let words = texts.flatMap { fold($0).split { !$0.isLetter && !$0.isNumber } }, wanted = squash(target)
    guard !wanted.isEmpty else { return false }
    return words.indices.contains { start in
      var found = ""
      for w in words[start...] where found.count < wanted.count { found += w }
      return found == wanted
    }
  }

  /// Letters and digits, except in scripts that don't put spaces between words (or glue endings to them, like Korean):
  /// those have no boundary to look for.
  private static func isWordCharacter(_ c: Character) -> Bool {
    guard c.isLetter || c.isNumber, let v = c.unicodeScalars.first?.value else { return false }
    let unspaced: [ClosedRange<UInt32>] = [0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3040...0x30FF, 0x3400...0x4DBF,
                                           0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0x20000...0x2FFFF]
    return !unspaced.contains { $0.contains(v) }
  }
}

enum ElementMatching {
  static let inputRoles: Set<String> = ["textField", "secureTextField", "textfield", "securetextfield", "search", "textarea"]
  static let tappableRoles: Set<String> = ["button", "tab", "cell", "switch", "link", "textField", "secureTextField"]

  /// 0 is the strongest match; nil is no match. Values below `looseTier` are exact or case-insensitive.
  static let looseTier = 6
  static func tier(_ e: UIElement, _ target: String) -> Int? {
    let id = e.identifier.flatMap { $0.isEmpty ? nil : $0 }
    let label = e.label.flatMap { $0.isEmpty ? nil : $0 }
    // What an input holds was typed by somebody; it says nothing about which input this is.
    let value = inputRoles.contains(e.role) ? nil : e.value.flatMap { $0.isEmpty ? nil : $0 }
    let cleaned = TextMatch.clean(target), folded = TextMatch.fold(target)
    if id == target { return 0 }
    if label.map(TextMatch.clean) == cleaned { return 1 }
    if value.map(TextMatch.clean) == cleaned { return 2 }
    if id?.lowercased() == folded { return 3 }
    if label.map(TextMatch.fold) == folded { return 4 }
    if value.map(TextMatch.fold) == folded { return 5 }
    if let id, TextMatch.loose(id, target) { return 6 }
    if let label, TextMatch.loose(label, target) { return 7 }
    if let value, TextMatch.loose(value, target) { return 8 }
    return nil
  }

  static func isOnScreen(_ e: UIElement, _ tree: UITree) -> Bool {
    guard tree.screenSize.x > 0, tree.screenSize.y > 0 else { return true }
    let f = e.frame
    return f.width > 0 && f.height > 0 && f.x < tree.screenSize.x && f.x + f.width > 0
      && f.y < tree.screenSize.y && f.y + f.height > 0
  }

  /// All matches of the strongest tier that has any, in document order.
  static func best(_ target: String, in elements: [UIElement], maxTier: Int = 8) -> (tier: Int, hits: [UIElement])? {
    var bestTier = Int.max, hits: [UIElement] = []
    for e in elements {
      guard let t = tier(e, target), t <= maxTier, t <= bestTier else { continue }
      if t < bestTier { bestTier = t; hits = [] }
      hits.append(e)
    }
    return hits.isEmpty ? nil : (bestTier, hits)
  }

  /// Two hits that are one thing on screen (a button and the text inside it).
  private static func sameSpot(_ a: UIElement, _ b: UIElement) -> Bool {
    a.frame.contains(Point(x: b.frame.midX, y: b.frame.midY)) || b.frame.contains(Point(x: a.frame.midX, y: a.frame.midY))
  }

  /// Picks the one element meant among equal matches, or nil when two different things are equally likely.
  /// `asEquals` ignores that a control is likelier than a text.
  static func unique(_ hits: [UIElement], asEquals: Bool = false, in tree: UITree) -> UIElement? {
    func score(_ e: UIElement) -> Int {
      var s = 0
      if isOnScreen(e, tree) { s += 100 }
      if asEquals { return s }
      if tappableRoles.contains(e.role) { s += 20 } else if e.role == "other" { s += 10 }
      if e.enabled { s += 5 }
      return s
    }
    guard let top = hits.map(score).max() else { return nil }
    let finalists = hits.filter { score($0) == top }
    guard let first = finalists.first else { return nil }
    return finalists.allSatisfy { sameSpot(first, $0) } ? first : nil
  }
}
