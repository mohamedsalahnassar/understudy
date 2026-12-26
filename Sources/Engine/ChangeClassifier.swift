// Why does a step that used to work no longer match? Rules over the screen memory was recorded on and the screen now.
// Nothing here decides whether a step passes; it only names the change. See docs/guide/app-changes.md.
import Foundation
import UnderstudyCore

/// What decision memory keeps of the screen a decision was made on: names and places, never what fields contain.
public struct ScreenSketch: Codable, Hashable, Sendable {
  public struct Item: Codable, Hashable, Sendable {
    public var role: String
    public var id: String?
    public var label: String?
    public var x: Int, y: Int, w: Int, h: Int
    public var enabled: Bool
    var name: String { "\(role)|\(id ?? "")|\(label ?? "")" }
    var midX: Double { Double(x) + Double(w) / 2 }
    var midY: Double { Double(y) + Double(h) / 2 }
    var described: String { label.map { "\(role) \"\($0)\"" } ?? id.map { "\(role) id=\($0)" } ?? role }
  }
  public var width: Int, height: Int
  public var items: [Item]
  /// Index of the element the decision was about.
  public var target: Int?

  static let maxItems = 150

  /// `tree` must already have its secrets replaced by tokens.
  init(_ tree: UITree, target ref: String? = nil) {
    func int(_ d: Double) -> Int { d.isFinite ? Int(max(-100_000, min(100_000, d)).rounded()) : 0 }
    func some(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }
    width = int(tree.screenSize.x); height = int(tree.screenSize.y); items = []
    for e in tree.elements {
      let isTarget = ref != nil && e.ref == ref
      guard isTarget || ElementResolver.isOnScreen(e, tree) && (some(e.label) ?? some(e.identifier)) != nil else { continue }
      guard isTarget || items.count < Self.maxItems else { continue }
      if isTarget { target = items.count }
      items.append(Item(role: e.role, id: some(e.identifier), label: some(e.label), x: int(e.frame.x), y: int(e.frame.y),
                        w: int(e.frame.width), h: int(e.frame.height), enabled: e.enabled))
    }
  }

  var targetItem: Item? { target.flatMap { items.indices.contains($0) ? items[$0] : nil } }
  var showsKeyboard: Bool { items.filter { $0.label?.count == 1 && $0.label!.first!.isLetter }.count >= 10 }
  /// A tab bar is on every screen of an app and says nothing about which one this is.
  private var names: Set<String> { Set(items.filter { $0.role != "tab" }.map(\.name)) }
  /// How much of this screen is still there on the other one.
  func coverage(by other: ScreenSketch) -> Double {
    let mine = names
    return mine.isEmpty ? 0 : Double(mine.intersection(other.names).count) / Double(mine.count)
  }
  /// 1 for the same names on both screens, 0 for nothing in common.
  func similarity(to other: ScreenSketch) -> Double {
    let a = names, b = other.names, all = a.union(b).count
    return all == 0 ? 0 : Double(a.intersection(b).count) / Double(all)
  }
}

enum ChangeClassifier {
  /// What the rules found, with the element they found it on.
  struct Finding {
    var change: ChangeClassification
    /// `renamed`: what the control seems to be now. `insertedStep`: the one control that leads on, if it may be tapped.
    var element: UIElement?
    init(_ kind: ChangeKind, _ confidence: Double, _ rule: String, _ reason: String, element: UIElement? = nil) {
      change = ChangeClassification(kind: kind, confidence: confidence, reason: reason, classifier: "rule: \(rule)")
      self.element = element
    }
  }

  /// The screen is still the one that was recorded if at least this much of it is there.
  static let sameScreen = 0.6

  // MARK: The step worked, but not the way memory knew

  /// `picked` is what a fallback lane chose instead of what `old` says.
  static func picked(_ picked: UIElement?, insteadOf old: MemoryEntry, on now: UITree) -> Finding {
    let known = old.actions?.first?.locator, screen = ScreenSketch(now, target: picked?.ref)
    guard let picked, let known, known.isNamed else {
      if let a = old.actions?.first?.relativePoint, picked == nil || known == nil, a.x.isFinite {
        return Finding(.moved, 0.5, "other point", "the spot that was tapped before is no longer the right one")
      }
      return Finding(.unknown, 0.3, "none", "the step is carried out differently now")
    }
    let sameId = known.identifier != nil && known.identifier == some(picked.identifier)
    let sameLabel = known.label != nil && known.label == some(picked.label)
    let was = known.summary, isNow = describe(picked)
    if (known.identifier ?? "") == (picked.identifier ?? ""), (known.label ?? "") == (picked.label ?? "") {
      if known.context != nil { return Finding(.moved, 0.7, "look-alike with other neighbours", "\(was) is the same kind of control, but the texts around it are different") }
      if known.role != picked.role { return Finding(.renamed, 0.6, "same name, other role", "\(was) is a \(picked.role) now") }
      return Finding(.unknown, 0.4, "no longer unique", "several controls are called \(was) now")
    }
    if sameId || sameLabel {
      return Finding(.renamed, 0.95, sameId ? "same id, new label" : "same label, new id", "\(was) is now \(isNow)", element: picked)
    }
    if let r = renamed(old.seen, in: now), r.element?.ref == picked.ref { return r }
    guard let seen = old.seen else { return Finding(.unknown, 0.3, "none", "\(was) was used before, \(isNow) now") }
    if known.role == picked.role, let a = known.label, let b = some(picked.label), ElementResolver.shareAWord(a, b) {
      return Finding(.renamed, 0.6, "similar name", "\(was) seems to be \(isNow) now", element: picked)
    }
    if seen.coverage(by: screen) < sameScreen {
      return Finding(.branch, 0.6, "other layout", "this screen is laid out differently; \(isNow) does what \(was) did")
    }
    return Finding(.unknown, 0.3, "none", "\(was) was used before, \(isNow) now")
  }

  /// The recorded control is there under its name. Did it change places with what surrounds it? Scrolling, a keyboard or a
  /// longer text shift things without changing their order, so only a changed order counts.
  static func moved(_ old: ScreenSketch?, _ target: UIElement, on now: UITree) -> Finding? {
    guard let old, let was = old.targetItem else { return nil }
    let new = ScreenSketch(now, target: target.ref)
    guard let isNow = new.targetItem else { return nil }
    func unique(_ s: ScreenSketch) -> [String: ScreenSketch.Item] {
      Dictionary(grouping: s.items.filter { $0.name != was.name && $0.name != isNow.name && $0.role != "other" }, by: \.name).compactMapValues { $0.count == 1 ? $0[0] : nil }
    }
    let before = unique(old), after = unique(new)
    let shared = before.keys.filter { after[$0] != nil }
    guard shared.count >= 2 else { return nil }
    let passed = shared.filter { swapped(was, before[$0]!, isNow, after[$0]!) }.sorted()
    guard let first = passed.first else { return nil }
    // If the neighbour is what moved, it has changed places with the others too, and the target only with it.
    let mover = shared.filter { $0 != first && swapped(before[first]!, before[$0]!, after[first]!, after[$0]!) }
    guard passed.count > 1 || mover.isEmpty else { return nil }
    return Finding(.moved, passed.count > 1 ? 0.8 : 0.6, "other order", "\(was.described) is on the other side of \(before[first]!.described) now")
  }

  /// Whether a and b changed sides between two screens.
  private static func swapped(_ a: ScreenSketch.Item, _ b: ScreenSketch.Item, _ a2: ScreenSketch.Item, _ b2: ScreenSketch.Item) -> Bool {
    func side(_ d: Double) -> Int { abs(d) < 8 ? 0 : d < 0 ? -1 : 1 }
    let v = side(a.midY - b.midY), v2 = side(a2.midY - b2.midY)
    if v != 0, v2 != 0 { return v != v2 }
    guard v == 0, v2 == 0 else { return false }
    let h = side(a.midX - b.midX), h2 = side(a2.midX - b2.midX)
    return h != 0 && h2 != 0 && h != h2
  }

  // MARK: The target isn't there

  struct Situation {
    var old: MemoryEntry
    /// What is on screen now, secrets as tokens.
    var now: UITree
    /// The screen the step before this one acted on, in this run.
    var previous: ScreenSketch?
    /// What memory knows of the steps that come after this one.
    var upcoming: [MemoryEntry] = []
    /// App Map id of the screen now.
    var screenId: String?
    /// Playbooks that say they provide something and that work on the screen shown now.
    var providers: [String] = []
  }

  static func missing(_ s: Situation) -> Finding {
    let now = ScreenSketch(s.now), was = s.old.actions?.first?.locator?.summary ?? "the target"
    let coverage = s.old.seen?.coverage(by: now) ?? 0
    let expected = coverage >= sameScreen

    if let r = renamed(s.old.seen, in: s.now) ?? renamed(byNameOnly: s.old, in: s.now) { return r }
    if let popup = Popup(s.now) {
      if let word = trouble(popup.text) { return Finding(.regression, 0.7, "error message", "the app reports a problem (\"\(word)\") instead of showing \(was)") }
      return Finding(.insertedStep, popup.isSystem ? 0.8 : 0.7, "new dialog", "a dialog that was not there before covers the screen: \"\(popup.title)\"")
    }
    if expected { return Finding(.regression, 0.7, "control gone", "the screen is the same as before, but \(was) is gone from it") }
    guard s.old.seen != nil else { return Finding(.unknown, 0.2, "none", "\(was) is not on screen, and memory has no picture of the screen it was on") }

    if let p = s.previous, p.similarity(to: now) >= 0.8 {
      return Finding(.regression, 0.85, "no effect", "the app is still on the screen of the step before, so that step no longer leads to \(was)")
    }
    if let next = s.upcoming.first(where: { e in
      guard let l = e.actions?.first?.locator, let seen = e.seen else { return false }
      return ElementResolver.resolve(l, in: s.now) != nil && seen.coverage(by: now) >= 0.75
    }) {
      return Finding(.removedStep, 0.8, "a later step fits", "the app is already on the screen of a later step: \"\(next.step)\"")
    }
    if asksToSignIn(s.now), s.old.seen?.items.contains(where: { $0.role == "secureTextField" }) != true {
      return Finding(.preconditionMissing, 0.9, "sign-in screen", "the app asks to sign in, so this playbook needs a signed-in user first")
    }
    if let p = s.providers.first {
      return Finding(.preconditionMissing, 0.7, "screen of another playbook", "the app is on a screen that the playbook \"\(p)\" takes care of")
    }
    let texts = s.now.elements.filter { $0.role != "button" }.compactMap(\.label).joined(separator: " ")
    if let word = trouble(texts), now.items.count <= 12 { return Finding(.regression, 0.6, "error screen", "the app reports a problem (\"\(word)\") instead of showing \(was)") }
    if let way = wayOn(s.now) {
      return Finding(.insertedStep, way.mayTap ? 0.75 : 0.6, way.mayTap ? "one way on" : "asks for a decision",
                     "a screen that was not there before comes first; it goes on with \(describe(way.button))", element: way.mayTap ? way.button : nil)
    }
    if let id = s.screenId, id == s.old.screenId {
      return Finding(.branch, 0.5, "same screen, other layout", "this is the recorded screen in another layout, without \(was)")
    }
    return Finding(.unknown, 0.2, "none", "\(was) is not on screen, and nothing explains why")
  }

  // MARK: Signs

  /// The recorded target under a new name: the same id or label, or something new in its place.
  static func renamed(_ old: ScreenSketch?, in now: UITree) -> Finding? {
    guard let old, let t = old.targetItem, t.id != nil || t.label != nil else { return nil }
    let shown = now.elements.filter { $0.role == t.role && ElementResolver.isOnScreen($0, now) }
    func one(_ m: [UIElement]) -> UIElement? { m.count == 1 ? m[0] : nil }
    if let id = t.id, let e = one(shown.filter { $0.identifier == id }), some(e.label) != t.label {
      return Finding(.renamed, 0.95, "same id, new label", "\(t.described) is now \(describe(e))", element: e)
    }
    if let label = t.label, let e = one(shown.filter { $0.label == label }), some(e.identifier) != t.id {
      return Finding(.renamed, 0.95, "same label, new id", "\(t.described) has the id \(e.identifier ?? "(none)") now instead of \(t.id ?? "(none)")", element: e)
    }
    // Both changed. Then the rest of the screen has to be the same one, with one new control in the old one's place.
    let new = ScreenSketch(now)
    guard old.coverage(by: new) >= sameScreen, ElementResolver.hittableRoles.contains(t.role) else { return nil }
    let known = Set(old.items.map(\.name))
    let fresh = shown.filter { e in !known.contains("\(e.role)|\(some(e.identifier) ?? "")|\(some(e.label) ?? "")") }
    let shift = offset(old, new)
    let near = fresh.filter { abs($0.frame.midX - t.midX) <= Double(old.width) * 0.12 && abs($0.frame.midY - t.midY - shift) <= Double(old.height) * 0.04 }
    guard let e = one(near) else { return nil }
    return Finding(.renamed, 0.75, "same place", "\(t.described) is gone, and \(describe(e)) is in its place", element: e)
  }

  /// Entries from before sketches were kept still know the name.
  private static func renamed(byNameOnly old: MemoryEntry, in now: UITree) -> Finding? {
    guard old.seen == nil, let l = old.actions?.first?.locator, let id = l.identifier else { return nil }
    let m = now.elements.filter { $0.role == l.role && $0.identifier == id }
    guard m.count == 1, some(m[0].label) != l.label else { return nil }
    return Finding(.renamed, 0.9, "same id, new label", "\(l.summary) is now \(describe(m[0]))", element: m[0])
  }

  /// How far the things that are on both screens have shifted vertically: the median.
  private static func offset(_ a: ScreenSketch, _ b: ScreenSketch) -> Double {
    let there = Dictionary(b.items.map { ($0.name, $0.midY) }, uniquingKeysWith: { x, _ in x })
    let d = a.items.filter { $0.role != "tab" }.compactMap { i in there[i.name].map { $0 - i.midY } }.sorted()
    return d.isEmpty ? 0 : d[d.count / 2]
  }

  private static func has(_ t: String, _ pattern: String) -> Range<String.Index>? { t.range(of: pattern, options: [.regularExpression, .caseInsensitive]) }

  static func asksToSignIn(_ t: UITree) -> Bool {
    let shown = t.elements.filter { ElementResolver.isOnScreen($0, t) }
    guard shown.contains(where: { $0.role == "secureTextField" }) else { return false }
    return shown.contains { e in [e.label, e.identifier].compactMap { $0 }.contains { has($0, #"(log|sign)[ _-]?(in|on)\b|login|signin"#) != nil } }
  }

  private static func trouble(_ text: String) -> String? {
    has(text, #"\b(error|failed|failure|something went wrong|went wrong|unable to|could ?n[o']t|couldn't|try again|not available|crashed)\b"#).map { String(text[$0]) }
  }

  /// Buttons that only lead on. Anything that agrees to something, buys or deletes is for a person to decide.
  private static let leadsOn: Set<String> = ["continue", "next", "skip", "got it", "not now", "maybe later", "later", "close", "done", "get started", "start", "ok", "okay", "dismiss",
                                             "no thanks", "let's go", "x"]
  private static let decides: Set<String> = ["accept", "accept all", "allow", "agree", "i agree", "agree and continue", "accept and continue", "reject", "reject all", "decline", "deny", "confirm", "yes", "no"]

  /// The control that gets past a screen, if it is clear which one.
  static func wayOn(_ t: UITree) -> (button: UIElement, mayTap: Bool)? {
    let shown = t.elements.filter { ElementResolver.isOnScreen($0, t) && $0.enabled }
    // A screen with fields, switches or tabs is a place to be, not one to get past.
    guard !shown.contains(where: { ["textField", "secureTextField", "switch", "tab", "cell"].contains($0.role) }) else { return nil }
    let buttons = shown.filter { $0.role == "button" || $0.role == "link" }
    guard (1...4).contains(buttons.count) else { return nil }
    func named(_ words: Set<String>) -> [UIElement] { buttons.filter { words.contains(Popup.plain($0.label ?? "")) } }
    let on = named(leadsOn), asks = named(decides)
    if let first = asks.first { return (first, false) }
    if on.count == 1 { return (on[0], true) }
    // "Skip" next to "Next": skipping gets past all of it at once.
    if on.count > 1, let skip = on.first(where: { ["skip", "not now", "maybe later", "later", "no thanks", "close", "dismiss"].contains(Popup.plain($0.label ?? "")) }) { return (skip, true) }
    return nil
  }

  private static func some(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }
  static func describe(_ e: UIElement) -> String { some(e.label).map { "\(e.role) \"\($0)\"" } ?? some(e.identifier).map { "\(e.role) id=\($0)" } ?? e.role }

  // MARK: Model fallback

  /// Asked only when no rule fits, in this order; the first yes decides. The judge can only say yes or no, so the answer is
  /// always one of these kinds or `unknown`.
  static let questions: [(kind: ChangeKind, claim: String)] = [
    (.preconditionMissing, "This screen asks the user to sign in or to create an account"),
    (.insertedStep, "This screen is an announcement, an introduction, an offer or a consent request that the user has to get past"),
  ]
}
