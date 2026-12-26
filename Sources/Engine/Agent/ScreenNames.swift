// The names an agent reads and a step writes: the controls of a screen as a list, and which names will not hold tomorrow.
import Foundation
import ModelKit
import UnderstudyCore

/// What names a control in every snapshot, unlike its ref.
struct ElementKey: Hashable, Sendable {
  var role: String
  var identifier: String?
  var label: String?

  init(_ e: UIElement) { role = e.role; identifier = e.identifier.flatMap(Self.clean); label = e.label.flatMap(Self.clean).map(ScreenText.spaces) }

  static func clean(_ s: String) -> String? {
    let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty ? nil : t
  }
}

enum ScreenNames {
  /// One line of a screen or of the app's words: no line breaks, no way to write a mark of the screen list.
  static func plain(_ s: String, _ max: Int = 120) -> String {
    let one = s.replacingOccurrences(of: "<", with: "‹").replacingOccurrences(of: ">", with: "›")
      .split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    return one.count > max ? String(one.prefix(max)) + "…" : one
  }

  /// The group that is a bar, not a control in it: tapping it does nothing, and a name like "Toolbar" invites it.
  static func isBarContainer(_ e: UIElement) -> Bool {
    e.role == "other" && [e.label, e.identifier].compactMap { $0?.lowercased() }
      .contains { $0.hasSuffix("toolbar") || $0.hasSuffix("tab bar") || $0.hasSuffix("navigation bar") || $0.hasSuffix("nav bar") }
  }

  /// What a step can name: every named element. An input field with no name of its own goes by the one taken from what is around it.
  static func controls(_ tree: UITree) -> [UIElement] {
    let paying = InputFields.isPaymentScreen(tree)
    return Array(FieldNames.naming(tree).elements.filter { e in
      // What a button without a name does is a guess, and where money is asked for nobody guesses.
      !isBarContainer(e) && !(paying && e.role == "button" && FieldNames.isPlace(e.label ?? "")) && (ElementKey.clean(e.label ?? "") != nil || ElementKey.clean(e.identifier ?? "") != nil)
    }.prefix(120))
  }

  /// One line for each: its role and what a step can say about it.
  static func list(_ controls: [UIElement], beside: (UIElement) -> String?) -> [String] {
    // Controls of different rows that share a name, such as an "Add" beside every suggestion.
    let tappable: Set<String> = ["button", "link", "menuItem", "tab", "switch", "image", "cell"]
    let names = Dictionary(controls.filter { tappable.contains($0.role) }.map { ($0.label ?? "", 1) }, uniquingKeysWith: +)
    let ids = Dictionary(controls.map { ($0.identifier ?? "", 1) }, uniquingKeysWith: +)
    return controls.map { e in
      var s = e.role
      if let l = e.label, !l.isEmpty { s += " \"\(plain(l))\"" }
      if let id = e.identifier, !id.isEmpty { s += " id=\(plain(id, 60))" }
      if let v = e.value, !v.isEmpty { s += " value=\"\(plain(v))\"" }
      if InputFields.fieldRoles.contains(e.role), e.role != "secureTextField", (e.value ?? "").isEmpty { s += " empty" }
      if tappable.contains(e.role), let l = e.label, !l.isEmpty, let n = names[l], n > 1, (e.identifier ?? "").isEmpty || ids[e.identifier ?? ""]! > 1 {
        let y = beside(e)
        s += " (one of \(n) with this name" + (y.map { "; next to \"\(plain($0, 60))\"" } ?? "") + ")"
      }
      if !e.enabled { s += " disabled" }
      return s
    }
  }

  // MARK: Names that hold

  /// What the screen says outside input fields: what a field holds is input, not something the app answered.
  static func shown(_ tree: UITree) -> [String] {
    tree.elements.filter { !InputFields.fieldRoles.contains($0.role) }.flatMap { [$0.label, $0.value].compactMap { $0.map(ScreenText.spaces) } }
  }

  private static let dateShapes = ["MMMM d", "MMM d", "d MMMM", "d MMM", "d. MMMM", "yyyy-MM-dd", "M/d/yyyy", "M/d/yy", "MM/dd/yyyy",
                                   "dd/MM/yyyy", "d/M/yyyy", "dd.MM.yyyy", "d.M.yyyy", "EEEE, d", "EEEE d", "EEE, d", "EEE d"]

  /// Whether a text holds today's date, or today's weekday with the day: a test naming it fails tomorrow.
  static func dated(_ text: String, now: Date) -> Bool {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    return dateShapes.contains { shape in
      f.dateFormat = shape
      let p = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: f.string(from: now)) + "(?:st|nd|rd|th)?(?![\\p{L}\\p{N}])"
      return text.range(of: p, options: [.regularExpression, .caseInsensitive]) != nil
    }
  }

  /// Whether a text names a day, a time of day or a span that runs on: a test holding it fails later.
  static func unsteady(_ text: String, now: Date) -> Bool { dated(text, now: now) || ScreenText.hasClockTime(text) || ScreenText.hasSpan(text) }

  /// The name a step writes for a control: the identifier instead of a label that holds today's date, unless the
  /// identifier counts the day too ("day.23").
  static func target(_ k: ElementKey, preferIdentifier: Bool, now: Date) -> String? {
    if preferIdentifier, let l = k.label, dated(l, now: now), let i = k.identifier, !i.isEmpty, !dated(i, now: now),
       !i.split(whereSeparator: { !$0.isNumber }).contains(where: { Int($0) == Calendar.current.component(.day, from: now) }) { return i }
    return k.label ?? k.identifier
  }

  /// What to write for a control whose label holds the time of day: an identifier that does not move with it and that
  /// one element carries, else the label without the time when that names one control. Nil: keep the label, in doubt.
  static func stableName(_ k: ElementKey, in tree: UITree, now: Date) -> String? {
    guard let label = k.label, ScreenText.hasClockTime(label) else { return nil }
    if let i = k.identifier, !dated(i, now: now), !ScreenText.hasClockTime(i), tree.elements.filter({ $0.identifier == i }).count == 1,
       numbers(i).isDisjoint(with: clockNumbers(label)) { return i }
    guard let rest = ScreenText.withoutClock(label) else { return nil }
    let alike = tree.elements.filter { e in
      e.label.map { (ScreenText.withoutClock($0) ?? ScreenText.spaces($0)).lowercased() == rest.lowercased() } == true
    }
    return alike.count == 1 ? rest : nil
  }

  private static func numbers(_ s: String) -> Set<String> { Set(s.split { !$0.isNumber }.map(String.init)) }
  /// The numbers an identifier made from these times could hold, on either clock and run together.
  private static func clockNumbers(_ label: String) -> Set<String> {
    var out = Set<String>(), rest = ScreenText.spaces(label)[...]
    while let r = rest.range(of: ScreenText.clockPattern, options: .regularExpression) {
      let parts = rest[r].split { !$0.isNumber }.map(String.init)
      if parts.count >= 2, let h = Int(parts[0]) {
        for hour in Set([h, h % 12, h % 12 + 12]) { out.formUnion(["\(hour)", "\(hour)\(parts[1])", String(format: "%02d", hour) + parts[1]]) }
        out.formUnion(parts)
      }
      rest = rest[r.upperBound...]
    }
    return out
  }

  /// The text of its row that a step names beside a tapped control whose name is not its own, or nil. `tree` is the
  /// screen that was tapped. A text that changes by itself or holds a secret is never written.
  static func neighbour(of e: UIElement, in tree: UITree, now: Date, mask: ScreenMask) -> String? {
    let named = FieldNames.naming(tree), k = ElementKey(e)
    guard let shown = named.element(e.ref),
          let x = stableName(k, in: tree, now: now) ?? target(k, preferIdentifier: true, now: now) else { return nil }
    return HeuristicDecider.neighbour(of: shown, named: x, kind: e.role == "switch" ? "switch" : nil, in: named) {
      !unsteady($0, now: now) && !mask.holds($0) && !$0.contains(TemplateData.mask)
    }
  }
}
