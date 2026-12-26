// Decision memory: what a passing step did, replayed next time without a model (lane L0).
// One JSON file per playbook; disposable (delete it and the next run relearns).
import CryptoKit
import Foundation
import UnderstudyCore

public struct MemoryKey: Hashable, Sendable {
  /// Assertion interpretations don't depend on the screen they were first read on.
  public static let anyScreen = "*"
  /// Judged assertions are tied to the exact screen content the judge approved.
  static let approvedPrefix = "screen:"
  public var isApprovedScreen: Bool { signature.hasPrefix(Self.approvedPrefix) }
  public var playbookId: String
  public var platform: Platform
  public var scenario: String
  public var keyword: StepKeyword   // effective: the same words mean something else as a Given than as a Then
  /// Plain data substituted, secrets as `${name}` (masked, two different secrets would look the same), with the step's
  /// doc string and table.
  public var step: String
  public var signature: String
  public init(playbookId: String, platform: Platform, scenario: String, keyword: StepKeyword = .when, step: String, signature: String) {
    self.playbookId = playbookId; self.platform = platform; self.scenario = scenario; self.keyword = keyword
    self.step = step.trimmingCharacters(in: .whitespacesAndNewlines); self.signature = signature
  }
  public var id: String {
    let joined = [playbookId, platform.rawValue, scenario, keyword.rawValue, step, signature].map { "\($0.utf8.count):\($0)" }.joined()
    return SHA256.hash(data: Data(joined.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
  }
}

public struct StoredAction: Codable, Hashable, Sendable {
  public var kind: PlannedAction.Kind
  public var locator: Locator?
  /// Only for targets with no accessibility element: position as a fraction of the screen.
  public var relativePoint: Point?
  /// With a relative point: the digest of the screen it was recorded on. Elsewhere it may hit something else.
  public var screen: String?
  public var text: String?       // secrets appear as ${name}, never as values
}

public struct MemoryEntry: Codable, Sendable {
  public var platform: Platform
  public var scenario: String
  public var keyword: StepKeyword
  public var step: String
  public var signature: String
  public var actions: [StoredAction]?
  public var assertion: Assertion?   // how a model read an assertion step; the check itself always runs live
  public var learnedFrom: Lane
  public var hits: Int
  public var strikes: Int            // consecutive failed scenarios this entry took part in
  public var order: Int              // learning order, so a listing reads like the scenario
  public var createdAt: Date
  public var lastHitAt: Date?
  /// The screen the decision was made on, to tell later what changed. Missing in old entries.
  public var seen: ScreenSketch?
  /// App Map id of that screen.
  public var screenId: String?
  /// Why this entry has to prove itself again. It is still replayed where its target is found by name; a pass clears this.
  public var stale: String?
  /// Texts on the approved screen that the judged claim is about. Only to explain a later difference.
  public var reliedOn: [String]?
  /// Failed too often in a row to be replayed. Kept, so that what replaces it is a proposal and not a silent change.
  public var isRetired: Bool { actions != nil && strikes >= DecisionMemory.maxStrikes }
  /// This assertion passes without a model only on the exact screen a judge approved.
  public var needsApprovedScreen: Bool { assertion != nil && signature.hasPrefix(MemoryKey.approvedPrefix) }
  func belongs(to k: MemoryKey) -> Bool { scenario == k.scenario && keyword == k.keyword && step == k.step && platform == k.platform }
}

extension UITree {
  /// Everything the tree says, in document order, with who contains whom and where things are. `signature()` leaves out
  /// values, order and positions. Two screens with the same digest look the same to anything that reads the tree.
  func contentDigest() -> String {
    let index = Dictionary(elements.enumerated().map { ($1.ref, $0) }, uniquingKeysWith: { a, _ in a })
    let parts = elements.map { e -> String in
      let f = e.frame, place = [f.x, f.y, f.width, f.height].map { $0.isFinite ? String(format: "%.0f", $0) : "?" }.joined(separator: " ")
      let inside = e.children.map { index[$0].map(String.init) ?? "?" }.joined(separator: " ")
      // Lengths in front, so that no text can pass for the boundary between two fields.
      return [e.role, e.identifier ?? "", e.label ?? "", e.value ?? "", e.enabled ? "1" : "0", place, inside].map { "\($0.utf8.count):\($0)" }.joined()
    }
    let text = "\(platform.rawValue) \(Int(screenSize.x))x\(Int(screenSize.y)) " + parts.map { "\($0.utf8.count):\($0)" }.joined()
    return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
  }

  /// What a judged claim is compiled into: everything the screen says, in order, with what contains what and how the parts
  /// lie relative to each other. Unlike `contentDigest`, it stays the same when the whole page shifts by some points, and it
  /// ignores the clock and battery in the status bar. Claims about places are never compiled (`StepLanguage.dependsOnLooks`).
  func claimDigest() -> String {
    let said = elements.filter { !isStatusBar($0) }
    let index = Dictionary(said.enumerated().map { ($1.ref, $0) }, uniquingKeysWith: { a, _ in a })
    func whole(_ d: Double) -> Double { d.isFinite ? d.rounded() : 0 }
    let order = said.indices.sorted { i, j in
      let a = said[i].frame, b = said[j].frame
      return (whole(a.y), whole(a.x), i) < (whole(b.y), whole(b.x), j)
    }
    let parts = said.map { e -> String in
      let inside = e.children.map { index[$0].map(String.init) ?? "?" }.joined(separator: " ")
      return [e.role, e.identifier ?? "", e.label ?? "", e.value ?? "", e.enabled ? "1" : "0", ElementResolver.isOnScreen(e, self) ? "1" : "0", inside]
        .map { "\($0.utf8.count):\($0)" }.joined()
    } + [order.map(String.init).joined(separator: " ")]
    let text = "\(platform.rawValue) " + parts.map { "\($0.utf8.count):\($0)" }.joined()
    return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
  }
  private func isStatusBar(_ e: UIElement) -> Bool {
    guard e.frame.y + e.frame.height <= screenSize.y * 0.07, let t = e.label ?? e.value else { return false }
    return t.range(of: #"^(\d{1,2}:\d{2}( ?[AP]M)?|\d{1,3} ?%)$"#, options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// Something on screen that the tree only says is there: a picture without a description, a control without a name.
  /// The same digest then doesn't mean that the same thing is shown.
  var hasUndescribedParts: Bool {
    elements.contains { e in
      guard ElementResolver.isOnScreen(e, self), (e.label ?? "").isEmpty, (e.value ?? "").isEmpty, e.children.isEmpty else { return false }
      return e.role == "image" || (e.identifier ?? "").isEmpty && ["button", "link", "cell", "tab"].contains(e.role)
    }
  }
}

/// What a step did instead of the approved decision, waiting for a person.
struct PendingDecision: Codable {
  var replaces: [String]             // ids of the entries it stands in for; empty if they stay valid
  var entry: MemoryEntry
  var proven = false                 // the scenario passed with it
}

public final class DecisionMemory: @unchecked Sendable {
  struct File: Codable {
    var version: Int; var playbookId: String; var entries: [String: MemoryEntry]
    var pending: [String: PendingDecision]?
    var held: [String: Date]?
  }
  /// Files of any other version are not read.
  /// 2: values of data named like a secret are masked in step texts.
  /// 3: approved screens include order, hierarchy and positions.
  /// 4: look-alike targets are tied to the texts around them instead of their position, labels are checked too.
  /// 5: keys use placeholder names instead of masked values, the step's keyword, doc string and table.
  static let version = 5
  /// Entries that took part in this many failed scenarios in a row are not replayed any more. Approvals are dropped,
  /// actions are kept to compare with (`MemoryEntry.isRetired`).
  static let maxStrikes = 2
  /// Approved screens kept per assertion step, so a screen with a clock on it can't grow the file forever.
  static let maxApprovedScreens = 5

  public let url: URL
  public let playbookId: String
  private let lock = NSLock()
  private var entries: [String: MemoryEntry]
  private var pending: [String: PendingDecision]
  private var held: [String: Date]           // checks that have passed before, by key id
  /// What the file held when it was last read or written here: anything else in it now comes from another run.
  private var known: (entries: Set<String>, pending: Set<String>, held: Set<String>) = ([], [], [])

  public static func url(root: URL, playbookId: String) -> URL {
    root.appendingPathComponent(safeFileName(playbookId) + ".json")
  }

  /// An unreadable or foreign file counts as empty memory: it is a cache, not a source of truth.
  public init(root: URL, playbookId: String) {
    url = Self.url(root: root, playbookId: playbookId); self.playbookId = playbookId
    let f = Self.read(url, playbookId)
    entries = f?.entries ?? [:]; pending = f?.pending ?? [:]; held = f?.held ?? [:]
    known = (Set(entries.keys), Set(pending.keys), Set(held.keys))
  }

  private static func read(_ url: URL, _ playbookId: String) -> File? {
    guard let d = try? Data(contentsOf: url), let f = try? EngineJSON.decoder().decode(File.self, from: d),
          f.version == version, f.playbookId == playbookId else { return nil }
    return f
  }

  public var count: Int { lock.withLock { entries.count } }
  public var all: [MemoryEntry] { lock.withLock { entries.values.sorted { ($0.scenario, $0.order) < ($1.scenario, $1.order) } } }

  public struct Hit: Sendable { public var key: MemoryKey; public var entry: MemoryEntry; public var sameScreen: Bool }

  /// Exact key first. Otherwise the same step learned on a slightly different screen, if its target is a uniquely
  /// named element that is also uniquely present now (keyboard up or down, a changed greeting).
  public func lookup(_ key: MemoryKey, in tree: UITree) -> Hit? {
    lock.withLock {
      if let e = entries[key.id], e.actions != nil, !e.isRetired, Self.resolves(e, tree, sameScreen: true) { return Hit(key: key, entry: e, sameScreen: true) }
      var any = key; any.signature = MemoryKey.anyScreen
      if let e = entries[any.id], e.assertion != nil { return Hit(key: any, entry: e, sameScreen: true) }
      if let e = approvals(key).max(by: { $0.order < $1.order }) {
        var k = key; k.signature = e.signature
        return Hit(key: k, entry: e, sameScreen: true)
      }
      let related = entries.values
        .filter { $0.actions != nil && !$0.isRetired && $0.belongs(to: key) && $0.signature != key.signature }
        .sorted { ($0.hits, $0.order) > ($1.hits, $1.order) }
      for e in related where Self.resolves(e, tree, sameScreen: false) {
        var k = key; k.signature = e.signature
        return Hit(key: k, entry: e, sameScreen: false)
      }
      return nil
    }
  }

  /// The entry that says a judge approved this very screen for this step.
  func approval(_ key: MemoryKey) -> MemoryEntry? { lock.withLock { key.isApprovedScreen ? entries[key.id] : nil } }
  /// Whether anything is stored for this wording of a step, on whatever screen.
  func knows(scenario: String, keyword: StepKeyword, step: String, platform: Platform) -> Bool {
    lock.withLock { entries.values.contains { $0.scenario == scenario && $0.keyword == keyword && $0.step == step && $0.platform == platform && !$0.isRetired } }
  }
  func hasApprovals(_ key: MemoryKey) -> Bool { lock.withLock { !approvals(key).isEmpty } }
  /// What the newest approval of this check was about.
  func approvedTexts(_ k: MemoryKey) -> [String] { lock.withLock { approvals(k).max { $0.order < $1.order }?.reliedOn ?? [] } }
  private func approvals(_ k: MemoryKey) -> [MemoryEntry] {
    entries.values.filter { $0.needsApprovedScreen && $0.belongs(to: k) }
  }

  private static func resolves(_ e: MemoryEntry, _ tree: UITree, sameScreen: Bool) -> Bool {
    guard let first = e.actions?.first else { return false }
    if let l = first.locator {
      return (sameScreen || (l.isNamed && l.context == nil)) && ElementResolver.resolve(l, in: tree) != nil
    }
    if first.relativePoint != nil { return sameScreen && first.screen == tree.contentDigest() }
    return sameScreen
  }

  public func record(_ key: MemoryKey, actions: [StoredAction]? = nil, assertion: Assertion? = nil, lane: Lane,
                     seen: ScreenSketch? = nil, screenId: String? = nil, reliedOn: [String]? = nil) throws {
    try lock.withLock {
      let now = Date()
      entries[key.id] = MemoryEntry(platform: key.platform, scenario: key.scenario, keyword: key.keyword, step: key.step, signature: key.signature,
                                    actions: actions, assertion: assertion, learnedFrom: lane, hits: 0, strikes: 0,
                                    order: entries[key.id]?.order ?? (entries.values.map(\.order).max() ?? 0) + 1,
                                    createdAt: entries[key.id]?.createdAt ?? now, lastHitAt: nil,
                                    seen: seen, screenId: screenId, reliedOn: reliedOn)
      if key.isApprovedScreen {
        for old in approvals(key).sorted(by: { $0.order > $1.order }).dropFirst(Self.maxApprovedScreens) {
          var k = key; k.signature = old.signature
          entries[k.id] = nil
        }
      }
      try save()
    }
  }
  public func noteHit(_ key: MemoryKey) throws {
    try lock.withLock {
      guard entries[key.id] != nil else { return }
      entries[key.id]!.hits += 1; entries[key.id]!.lastHitAt = Date()
      try save()
    }
  }
  public func invalidate(_ key: MemoryKey) throws {
    try lock.withLock { if entries.removeValue(forKey: key.id) != nil { try save() } }
  }
  /// After a scenario: a pass clears the strikes of the entries it used; a failure adds one and drops repeat offenders.
  /// `seen`: what the screens of those entries looked like this time. After a pass they are the new reference.
  public func settle(used keys: [MemoryKey], passed: Bool, seen: [String: (sketch: ScreenSketch, screenId: String?)] = [:]) throws {
    try lock.withLock {
      var changed = false
      for id in Set(keys.map(\.id)) {
        guard var e = entries[id] else { continue }
        let strikes = passed ? 0 : e.strikes + 1
        let update = passed ? seen[id] : nil, wasStale = passed && e.stale != nil
        guard strikes != e.strikes || update != nil || wasStale else { continue }
        e.strikes = strikes; changed = true
        if passed { e.stale = nil }
        if let update { e.seen = update.sketch; e.screenId = update.screenId }
        entries[id] = strikes >= Self.maxStrikes && e.actions == nil ? nil : e
      }
      if changed { try save() }
    }
  }

  // MARK: What changed

  private static func id(of e: MemoryEntry, in playbookId: String) -> String {
    MemoryKey(playbookId: playbookId, platform: e.platform, scenario: e.scenario, keyword: e.keyword, step: e.step, signature: e.signature).id
  }

  /// What is approved for this step, on whatever screen; the most used first.
  func approved(_ key: MemoryKey) -> [MemoryEntry] {
    lock.withLock { entries.values.filter { $0.actions != nil && $0.belongs(to: key) }.sorted { ($0.hits, $0.order) > ($1.hits, $1.order) } }
  }
  var screenIds: Set<String> { lock.withLock { Set(entries.values.compactMap(\.screenId)) } }

  /// The screen a step works on is not the one it was. Everything recorded on the old one has to prove itself again.
  func markStale(screenId: String, why: String) throws {
    try lock.withLock {
      var changed = false
      for (id, e) in entries where e.screenId == screenId && e.stale == nil { entries[id]!.stale = why; changed = true }
      if changed { try save() }
    }
  }
  func markStale(_ key: MemoryKey, why: String) throws {
    try lock.withLock {
      guard entries[key.id] != nil else { return }
      entries[key.id]!.stale = why
      try save()
    }
  }

  /// Whether this check has ever held. Then a failure now is a regression and not a wrong expectation.
  func hasHeld(_ key: MemoryKey) -> Bool { lock.withLock { held[key.id] != nil } }
  func noteHeld(_ key: MemoryKey) throws {
    try lock.withLock { if held[key.id] == nil { held[key.id] = Date(); try save() } }
  }

  // MARK: Pending decisions

  /// Files a decision that differs from the approved one. It changes nothing until a person accepts the proposal `id`.
  func propose(_ id: String, _ d: PendingDecision) throws {
    try lock.withLock {
      var d = d
      d.proven = d.proven || pending[id]?.proven == true
      pending[id] = d
      try save()
    }
  }
  /// The scenario these took part in passed, so the next run may use them again without a model, still marked as pending.
  func prove(_ ids: [String]) throws {
    try lock.withLock {
      let new = ids.filter { pending[$0]?.proven == false }
      for id in new { pending[id]!.proven = true }
      if !new.isEmpty { try save() }
    }
  }
  func pendingDecision(_ key: MemoryKey, in tree: UITree) -> MemoryEntry? {
    lock.withLock {
      pending.sorted { $0.key < $1.key }.map(\.value)
        .first { $0.proven && $0.entry.belongs(to: key) && Self.resolves($0.entry, tree, sameScreen: $0.entry.signature == key.signature) }?.entry
    }
  }
  public var pendingCount: Int { lock.withLock { pending.count } }

  /// A person accepted the proposal: its decision takes the place of the old one. False if it has none.
  @discardableResult public func apply(_ p: Proposal) throws -> Bool {
    try lock.withLock {
      guard let d = pending.removeValue(forKey: p.id) else { return false }
      var e = d.entry
      for id in d.replaces { if let old = entries.removeValue(forKey: id) { e.order = old.order } }
      e.strikes = 0; e.stale = nil
      entries[Self.id(of: e, in: playbookId)] = e
      try save()
      return true
    }
  }
  /// A person rejected it: forget the decision. The engine won't act that way again while the proposal says rejected.
  @discardableResult public func discard(_ p: Proposal) throws -> Bool {
    try lock.withLock {
      guard pending.removeValue(forKey: p.id) != nil else { return false }
      try save()
      return true
    }
  }
  /// `workDir` is the folder that holds `memory/` and `proposals/`.
  @discardableResult public static func apply(_ p: Proposal, workDir: URL) throws -> Bool {
    try DecisionMemory(root: workDir.appendingPathComponent("memory"), playbookId: p.playbookId).apply(p)
  }
  @discardableResult public static func discard(_ p: Proposal, workDir: URL) throws -> Bool {
    try DecisionMemory(root: workDir.appendingPathComponent("memory"), playbookId: p.playbookId).discard(p)
  }

  // MARK: Team sync

  /// What a copy of this memory holds that can be shared: the id of each entry with the entry itself.
  var identified: [(id: String, entry: MemoryEntry)] { lock.withLock { entries.map { ($0.key, $0.value) } } }

  /// Takes entries from another copy of the memory (a teammate's export). `incomingWins(local, incoming)` decides when an entry
  /// with the same id exists here; the others are added. Counters and review state of an adopted entry start from zero.
  @discardableResult func adopt(_ incoming: [(id: String, entry: MemoryEntry)], incomingWins: (MemoryEntry, MemoryEntry) -> Bool) throws -> (added: Int, replaced: Int) {
    try lock.withLock {
      var added = 0, replaced = 0
      for (id, e) in incoming.sorted(by: { $0.id < $1.id }) {
        var e = e
        if let old = entries[id] {
          guard incomingWins(old, e) else { continue }
          e.order = old.order; replaced += 1
        } else {
          e.order = (entries.values.map(\.order).max() ?? 0) + 1; added += 1
        }
        e.hits = 0; e.strikes = 0; e.stale = nil
        entries[id] = e
      }
      if added + replaced > 0 { try save() }
      return (added, replaced)
    }
  }

  @discardableResult public static func clear(root: URL, playbookId: String) throws -> Bool {
    let u = url(root: root, playbookId: playbookId)
    guard FileManager.default.fileExists(atPath: u.path) else { return false }
    try FileManager.default.removeItem(at: u)
    return true
  }

  private func save() throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    // Two devices can learn the same playbook at once, for example the sign-in that both need. Keep what the other one added.
    // The lock file stays out of the memory folder, which people put into git.
    let name = SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    let fd = open(FileManager.default.temporaryDirectory.appendingPathComponent("memory-\(name).lock").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    if fd >= 0 { flock(fd, LOCK_EX) }
    defer { if fd >= 0 { close(fd) } }
    if let now = Self.read(url, playbookId) {
      for (id, e) in now.entries where entries[id] == nil && !known.entries.contains(id) { entries[id] = e }
      for (id, d) in now.pending ?? [:] where pending[id] == nil && !known.pending.contains(id) { pending[id] = d }
      for (id, d) in now.held ?? [:] where held[id] == nil && !known.held.contains(id) { held[id] = d }
    }
    known = (Set(entries.keys), Set(pending.keys), Set(held.keys))
    try EngineJSON.encoder(pretty: true).encode(File(version: Self.version, playbookId: playbookId, entries: entries,
                                                       pending: pending.isEmpty ? nil : pending, held: held.isEmpty ? nil : held)).write(to: url, options: .atomic)
  }
}
