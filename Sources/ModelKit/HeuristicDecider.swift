// L0h: the zero-model lane. Parses the phrasings in skills/understudy-import/references/step-phrasebook.md and resolves
// them against the tree. Anything it is not sure about is `.unsupported`, and the engine asks a model lane.
//
// What the returned actions carry:
//   tap / type / clear  ref + identifier + label of the resolved element; `text` = the value to type
//   longPress / swipeRow  as tap; swipeRow's `text` = left | right
//   scroll / swipe      `text` = up | down | left | right
//   wait                `text` = milliseconds
//   pressKey            `text` = "back"
//   launch              nothing
// `${name}` tokens (secret values the engine hides) pass through untouched.
import Foundation
import UnderstudyCore

/// A step's wording, before it is matched against a screen.
indirect enum ParsedStep: Equatable {
  case launch
  case tap(target: String, kind: String?, quoted: Bool)
  case tapTab(target: String)
  case tapBeside(target: String, kind: String?, neighbour: String)
  /// A long press, or a swipe across a row; `on` is the tap that would name the same element.
  case longPress(on: ParsedStep)
  case swipeRow(String, on: ParsedStep)
  case type(value: String, field: String)
  case typeBeside(value: String, field: String, neighbour: String)
  case clear(field: String)
  case pressReturn
  case scroll(String)
  case swipe(String)
  case wait(ms: Int)
  case back
  case check(Assertion.Kind, target: String, expected: String?)

  var isTap: Bool {
    switch self { case .tap, .tapTab, .tapBeside: return true; default: return false }
  }
}

enum StepParser {
  private static let q = #""([^"]*)""#                 // a quoted literal
  private static let t = #""([^"]+)""#                 // a quoted, non-empty target
  private static let verb = #"I (?:tap|press|click)(?: on)?(?: the)?"#

  private static func match(_ s: String, _ pattern: String) -> [String?]? {
    guard let re = try? NSRegularExpression(pattern: "^(?:\(pattern))$", options: .caseInsensitive) else { return nil }
    let ns = s as NSString
    guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
    return (1..<m.numberOfRanges).map { i in
      let r = m.range(at: i)
      return r.location == NSNotFound ? nil : ns.substring(with: r)
    }
  }

  static func normalise(_ text: String) -> String {
    var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if !s.contains("\"") { s = s.replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"") }
    while s.hasSuffix(".") { s = String(s.dropLast()).trimmingCharacters(in: .whitespaces) }
    return s
  }

  private static func tapNaming(_ rest: String) -> ParsedStep? {
    switch parse("I tap \(rest)") {
    case let step? where step.isTap: return step
    default: return nil
    }
  }

  static func parse(_ text: String) -> ParsedStep? {
    let s = normalise(text)

    // Assertions first: "I should see …" is never an action.
    if let g = match(s, "(?:I )?(?:should )?see \(t)"), let x = g[0] { return .check(.visible, target: x, expected: nil) }
    if let g = match(s, "(?:I )?(?:should not|shouldn't|do not|don't) see \(t)"), let x = g[0] {
      return .check(.notVisible, target: x, expected: nil)
    }
    if let g = match(s, "(?:the )?\(t)(?: field)? should (?:contain|show) \(q)"), let f = g[0], let v = g[1] {
      return .check(.textContains, target: f, expected: v)
    }
    if let g = match(s, "(?:the )?\(t)(?: field)? should (?:be|equal)(?: exactly)? \(q)"), let f = g[0], let v = g[1] {
      return .check(.textEquals, target: f, expected: v)
    }
    if let g = match(s, "I should be on(?: the)? (?:\(t)|([^\"]+?)) screen"), let x = g[0] ?? g[1] {
      return .check(.screen, target: x, expected: nil)
    }

    if match(s, "(?:the )?app(?:lication)? is launched|I (?:launch|open)(?: the)? app(?:lication)?") != nil { return .launch }

    if match(s, "I press(?: the)? (?:return|enter) key") != nil { return .pressReturn }
    if let g = match(s, "I (?:long[- ]?press|long[- ]?tap|press and hold|tap and hold)(?: on)?(?: the)? (\".+)"), let x = g[0] {
      return tapNaming(x).map { .longPress(on: $0) }
    }
    if let g = match(s, "I swipe (left|right) on(?: the)? (\".+)"), let d = g[0], let x = g[1] {
      return tapNaming(x).map { .swipeRow(d.lowercased(), on: $0) }
    }
    if let g = match(s, "\(verb) (?:\(t)|([^\"]+?)) tab"), let x = g[0] ?? g[1] { return .tapTab(target: x) }
    if let g = match(s, "I open(?: the)? \(t) tab"), let x = g[0] { return .tapTab(target: x) }
    if let g = match(s, "\(verb) \(t)(?: (button|link|switch|field|option))? next to \(t)"), let x = g[0], let y = g[2] {
      return .tapBeside(target: x, kind: g[1]?.lowercased(), neighbour: y)
    }
    if let g = match(s, "\(verb) \(t)(?: (button|link|switch|field|option))?"), let x = g[0] {
      return .tap(target: x, kind: g[1]?.lowercased(), quoted: true)
    }
    if let g = match(s, "\(verb) ([^\"]+?)(?: (button|link|switch|field|option))?"), let x = g[0] {
      return .tap(target: x, kind: g[1]?.lowercased(), quoted: false)
    }

    if let g = match(s, "I (?:enter|type) \(q) (?:into|in)(?: the)? \(t)(?: (?:field|input))? next to \(t)"), let v = g[0], let f = g[1], let y = g[2] {
      return .typeBeside(value: v, field: f, neighbour: y)
    }
    if let g = match(s, "I (?:enter|type) \(q) (?:into|in)(?: the)? (?:\(t)(?: (?:field|input))?|([^\"]+?) (?:field|input))"),
       let v = g[0], let f = g[1] ?? g[2] {
      return .type(value: v, field: f)
    }
    if let g = match(s, "I fill(?: in)?(?: the)? \(t)(?: field)? with \(q)"), let f = g[0], let v = g[1] {
      return .type(value: v, field: f)
    }
    if let g = match(s, "I clear(?: the)? \(t)(?: (?:field|input))?"), let f = g[0] { return .clear(field: f) }

    if let g = match(s, "I scroll (up|down|left|right)"), let d = g[0] { return .scroll(d.lowercased()) }
    if let g = match(s, "I swipe (up|down|left|right)"), let d = g[0] { return .swipe(d.lowercased()) }
    if let g = match(s, #"I wait (\d+(?:\.\d+)?) seconds?"#), let n = g[0].flatMap(Double.init), n <= 600 {
      return .wait(ms: Int((n * 1000).rounded()))
    }
    if match(s, "I go back") != nil { return .back }
    return nil
  }
}

public struct HeuristicDecider: StepDecider {
  public let name = "heuristic"
  public init() {}
  /// Whether the rules can read this wording at all (whether they find it on screen is another matter).
  public static func reads(_ text: String) -> Bool { ControlStep.parse(text) != nil || StepParser.parse(text) != nil }
  /// A tap, a long press or a swipe on a row.
  public static func isTouch(_ text: String) -> Bool { isGesture(text) || StepParser.parse(text)?.isTap == true }
  /// A long press or a swipe on a row. Only the rules do these: a model asked for one would answer with a tap.
  public static func isGesture(_ text: String) -> Bool {
    switch StepParser.parse(text) { case .longPress, .swipeRow: return true; default: return false }
  }

  public func decide(_ ctx: StepContext) async throws -> (StepIntent, ModelUsage) {
    let started = Clock.monoMs()
    let intent = Self.intent(for: ctx.step.text, in: ctx.tree)
    return (intent, ModelUsage(provider: name, lane: .heuristic, latencyMs: Clock.monoMs() - started))
  }

  static func intent(for text: String, in tree: UITree) -> StepIntent {
    guard let parsed = StepParser.parse(text) else { return .unsupported(reason: "not a phrasebook step") }
    return intent(for: parsed, text, in: tree)
  }

  private static func intent(for parsed: ParsedStep, _ text: String, in tree: UITree) -> StepIntent {
    func gesture(_ kind: PlannedAction.Kind, _ direction: String?, on tap: ParsedStep) -> StepIntent {
      guard case let .act(taps) = intent(for: tap, text, in: tree) else { return intent(for: tap, text, in: tree) }
      return .act(taps.map { PlannedAction(kind: kind, ref: $0.ref, identifier: $0.identifier, label: $0.label, text: direction) })
    }
    switch parsed {
    case let .longPress(on): return gesture(.longPress, nil, on: on)
    case let .swipeRow(d, on): return gesture(.swipeRow, d, on: on)
    case .launch: return .act([PlannedAction(kind: .launch)])
    case let .scroll(d): return .act([PlannedAction(kind: .scroll, text: d)])
    case let .swipe(d): return .act([PlannedAction(kind: .swipe, text: d)])
    case let .wait(ms): return .act([PlannedAction(kind: .wait, text: String(ms))])
    case .back: return .act([PlannedAction(kind: .pressKey, text: "back")])
    case .pressReturn: return .act([PlannedAction(kind: .pressKey, text: "return")])
    case let .check(kind, target, expected):
      return .assert(Assertion(kind: kind, target: target, expected: expected, statement: text))
    case let .tap(target, kind, quoted):
      return act(.tap, findTap(target, kind: kind, quoted: quoted, in: tree), target)
    case let .tapBeside(target, kind, neighbour):
      let e = find(BesideStep(target: target, kind: kind, neighbour: neighbour), in: tree)
      guard let e else { return .unsupported(reason: "no single \"\(target)\" is next to \"\(neighbour)\"") }
      return .act([PlannedAction(kind: .tap, ref: e.ref, identifier: e.identifier, label: e.label)])
    case let .tapTab(target):
      return act(.tap, findTab(target, in: tree), target)
    case let .type(value, field):
      return act(.type, findInput(field, in: tree), field, text: value)
    case let .typeBeside(value, field, neighbour):
      guard let e = Self.find(BesideStep(target: field, kind: "field", neighbour: neighbour), in: tree) else {
        return .unsupported(reason: "no single \"\(field)\" field is next to \"\(neighbour)\"")
      }
      return .act([PlannedAction(kind: .type, ref: e.ref, identifier: e.identifier, label: e.label, text: value)])
    case let .clear(field):
      return act(.clear, findInput(field, in: tree), field)
    }
  }

  private static func act(_ kind: PlannedAction.Kind, _ element: UIElement?, _ target: String, text: String? = nil) -> StepIntent {
    guard let e = element else { return .unsupported(reason: "no single element on screen is clearly \"\(target)\"") }
    return .act([PlannedAction(kind: kind, ref: e.ref, identifier: e.identifier, label: e.label, text: text)])
  }

  static func findTap(_ target: String, kind: String?, quoted: Bool, in tree: UITree) -> UIElement? {
    var pool = tree.elements, anyCase = false
    switch kind {
    case "switch": pool = pool.filter { $0.role == "switch" }
    case "field": pool = pool.filter { ElementMatching.inputRoles.contains($0.role) }
    case .some(let wanted):      // button, link, option
      let named = pool.filter { $0.role == wanted && ElementMatching.tier($0, target) != nil }
      if named.isEmpty {
        // React Native shows many buttons and links as plain text. Something known to be another kind of control is never one.
        pool = pool.filter { ["text", "image", "other"].contains($0.role) || wanted == "option" && ["button", "cell"].contains($0.role) }
        anyCase = true
      } else { pool = named }
    case nil: break
    }
    // An unquoted target has to be named outright: "I tap the big red button" is for a model.
    let maxTier = quoted ? 8 : ElementMatching.looseTier - 1
    guard let found = ElementMatching.best(target, in: pool, maxTier: maxTier) else {
      return quoted ? findTimed(target, in: pool) ?? findTitled(target, in: pool, of: tree) ?? (kind == nil || kind == "button" ? FieldNames.button(named: target, in: tree) : nil) : nil
    }
    var hits = found.hits
    if anyCase {
      // "the Login button" with the texts Login and LOGIN on screen: the role can't tell them apart, so nothing here can.
      hits = pool.filter { e in ElementMatching.tier(e, target).map { $0 <= max(found.tier, ElementMatching.looseTier - 1) } == true }
    }
    guard let one = ElementMatching.unique(hits, in: tree) else { return nil }
    // A tab and a text of the same name elsewhere: that text may well be a button. P3 says which one is meant.
    if one.role == "tab", kind == nil, hits.contains(where: { $0.role != "tab" && ElementMatching.unique([one, $0], asEquals: true, in: tree) == nil }) { return nil }
    return one
  }

  /// A name written without the clock time the control's label holds: the whole of the rest, and one control only.
  private static func findTimed(_ target: String, in pool: [UIElement]) -> UIElement? {
    let hits = pool.filter { e in e.label.flatMap(ScreenText.withoutClock).map { TextMatch.fold($0) == TextMatch.fold(target) } == true }
    return hits.count == 1 ? hits[0] : nil
  }

  /// A card or row read as one name, "Vacation, 25 Mar 2027 at 2:08 PM, 90, days left", goes by its title, the part before
  /// the first comma. Only when nothing has the whole name, and one control only. The guard still sees the full name.
  static func findTitled(_ target: String, in pool: [UIElement], of tree: UITree) -> UIElement? {
    let wanted = TextMatch.fold(target)
    guard !wanted.contains(",") else { return nil }
    let hits = pool.filter { e in
      guard ElementMatching.tappableRoles.contains(e.role), !ElementMatching.inputRoles.contains(e.role), e.role != "tab",
            let l = e.label.map(TextMatch.fold), l.hasPrefix(wanted + ", ") else { return false }
      return l.count > wanted.count + 2
    }
    return hits.count == 1 && ElementMatching.isOnScreen(hits[0], tree) ? hits[0] : nil
  }

  static func findTab(_ target: String, in tree: UITree) -> UIElement? {
    let matching = tree.elements.filter { ElementMatching.tier($0, target) != nil }
    func pick(_ pool: [UIElement]) -> UIElement? {
      ElementMatching.best(target, in: pool).flatMap { ElementMatching.unique($0.hits, in: tree) }
    }
    let tabs = matching.filter { $0.role == "tab" }
    if !tabs.isEmpty { return pick(tabs) }
    // A tab bar is on screen and X is not in it: tapping some other "X" would be a guess.
    if tree.elements.contains(where: { $0.role == "tab" }) { return nil }
    let low = matching.filter { ElementMatching.tappableRoles.contains($0.role) && $0.frame.midY > tree.screenSize.y * 0.8 }
    if !low.isEmpty { return pick(low) }
    let tappable = matching.filter { ElementMatching.tappableRoles.contains($0.role) }
    return tappable.count == 1 ? tappable[0] : nil
  }

  static func findInput(_ field: String, in tree: UITree) -> UIElement? {
    let inputs = tree.elements.filter { ElementMatching.inputRoles.contains($0.role) }
    if let found = ElementMatching.best(field, in: inputs) { return ElementMatching.unique(found.hits, in: tree) }
    // A wrapper carrying the identifier around exactly one input.
    let wrappers = tree.elements.filter { $0.role == "other" && $0.identifier.map { $0.lowercased() == field.lowercased() || TextMatch.loose($0, field) } == true }
    if wrappers.count == 1 {
      let inside = wrappers[0].children.compactMap { tree.element($0) }.filter { ElementMatching.inputRoles.contains($0.role) }
      if inside.count == 1 { return inside[0] }
      if inside.isEmpty, wrappers[0].children.isEmpty { return wrappers[0] }
    }
    // A field with no name of its own goes by the one taken from what is around it.
    return FieldNames.field(named: field, in: tree)
  }
}
