// Safety rails: every UI action passes an `ActionGuard` before it reaches the device. `RuleGuard` matches `ForbiddenRule`s
// against the target element; `GuardedDriver` wraps any `DeviceDriver` so authored steps, replay, prerequisite playbooks
// and an exploring agent all go through the same check. Matches are appended to `<run dir>/guard.jsonl`.
import Foundation
import UnderstudyCore

// MARK: - Built-in rules

public enum BuiltinGuardRules {
  /// Deliberately short. Destructive account actions are denied; actions that reach real people or spend real money ask
  /// first (and are declined without a terminal, so CI never does them). Add more with `forbidden` in
  /// `.suite/discovery.yaml` or `deny_actions` under `policy` in `.suite/tools.yaml`.
  public static let rules: [ForbiddenRule] = [
    ForbiddenRule(pattern: "delete account", reason: "deletes a real account", source: "builtin"),
    ForbiddenRule(pattern: "delete my account", reason: "deletes a real account", source: "builtin"),
    ForbiddenRule(pattern: "erase all*", reason: "erases data in bulk", source: "builtin"),
    ForbiddenRule(pattern: "reset all settings", reason: "resets the device or app configuration", source: "builtin"),
    ForbiddenRule(pattern: "sign out of all devices", reason: "ends every session of the account", source: "builtin"),
    ForbiddenRule(pattern: "buy now", roles: ["button", "link"], effect: .confirm, reason: "may charge a real card", source: "builtin"),
    ForbiddenRule(pattern: "call", roles: ["button", "link"], effect: .confirm, reason: "may place a real phone call", source: "builtin"),
    ForbiddenRule(pattern: "call *", roles: ["button", "link"], effect: .confirm, reason: "may place a real phone call", source: "builtin"),
    ForbiddenRule(pattern: "send to *", roles: ["button", "link", "cell"], effect: .confirm, reason: "may message a real contact", source: "builtin"),
  ]
}

// MARK: - The rule guard

/// `check` answers with what the rules say: `.allowed` (nothing matched), `.denied` (a deny rule matched) or
/// `.confirmed` (a confirm rule matched: somebody has to say yes first; `GuardedDriver` asks and records the answer).
public struct RuleGuard: ActionGuard {
  public var rules: [ForbiddenRule]
  public init(rules: [ForbiddenRule]) { self.rules = rules }

  public func check(_ action: DeviceAction, target: UIElement?) -> (decision: GuardDecision, rule: ForbiddenRule?) {
    guard let target else { return (.allowed, nil) }
    switch action {
    case .tapElement, .tapPoint, .longPress, .swipeRow, .typeText, .clearText, .swipe: break
    default: return (.allowed, nil)
    }
    return match(target)
  }

  public func match(_ e: UIElement) -> (decision: GuardDecision, rule: ForbiddenRule?) {
    // What a person reads or what the app names the control. A text field's value is what somebody typed, not its name.
    let isInput = e.role == "textField" || e.role == "secureTextField"
    let texts = [e.label, e.identifier, isInput ? nil : e.value].compactMap { $0 }.filter { !$0.isEmpty }
    // Deny rules win over confirm rules when both match.
    var confirm: ForbiddenRule?
    for rule in rules {
      if let roles = rule.roles, !roles.contains(e.role) { continue }
      guard texts.contains(where: { Self.matches(rule.pattern, $0) }) else { continue }
      if rule.effect == .deny { return (.denied, rule) }
      confirm = confirm ?? rule
    }
    if let confirm { return (.confirmed, confirm) }
    return (.allowed, nil)
  }

  /// Tool calls: a rule matches the tool's name (qualified or bare) or any annotation (e.g. `destructive`).
  public func checkTool(name: String, annotations: [String] = []) -> (decision: GuardDecision, rule: ForbiddenRule?) {
    let bare = name.split(separator: ".", maxSplits: 1).last.map(String.init) ?? name
    var confirm: ForbiddenRule?
    for rule in rules {
      guard ([name, bare] + annotations).contains(where: { Self.matches(rule.pattern, $0) }) else { continue }
      if rule.effect == .deny { return (.denied, rule) }
      confirm = confirm ?? rule
    }
    return confirm.map { (.confirmed, $0) } ?? (.allowed, nil)
  }

  /// A pattern with `*` or `?` is a case-insensitive glob over the whole text. Anything else is a phrase: it matches
  /// when the text contains it as whole words, ignoring case; `-` and `_` count as spaces (identifiers).
  static func matches(_ pattern: String, _ text: String) -> Bool {
    let p = pattern.trimmingCharacters(in: .whitespaces)
    guard !p.isEmpty else { return false }
    if p.contains("*") || p.contains("?") { return fnmatch(p, text, FNM_CASEFOLD) == 0 }
    let norm = { (s: String) in s.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression).lowercased() }
    let hay = " " + norm(text).split(whereSeparator: \.isWhitespace).joined(separator: " ") + " "
    let needle = " " + norm(p).split(whereSeparator: \.isWhitespace).joined(separator: " ") + " "
    return hay.contains(needle)
  }
}

// MARK: - Log

/// Appends `GuardRecord`s as JSON lines. Safe to call from any thread; the file is created on the first record.
public final class GuardLog: @unchecked Sendable {
  private let lock = NSLock()
  public private(set) var url: URL?
  private var pending: [GuardRecord] = []
  public private(set) var records: [GuardRecord] = []

  public init(url: URL? = nil) { self.url = url }

  /// Points the log at a file. Records seen before are written first.
  public func attach(_ url: URL) {
    lock.withLock {
      self.url = url
      for r in pending { write(r, to: url) }
      pending = []
    }
  }

  public func append(_ r: GuardRecord) {
    lock.withLock {
      records.append(r)
      if let url { write(r, to: url) } else { pending.append(r) }
    }
  }

  private func write(_ r: GuardRecord, to url: URL) {
    guard var line = try? EngineJSON.encoder().encode(r) else { return }
    line.append(0x0A)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let h = try? FileHandle(forWritingTo: url) { defer { try? h.close() }; h.seekToEndOfFile(); h.write(line) } else { try? line.write(to: url) }
  }

  public static func read(_ url: URL) -> [GuardRecord] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap { try? EngineJSON.decoder().decode(GuardRecord.self, from: Data($0.utf8)) }
  }
}

// MARK: - Confirmation

public enum GuardConfirm {
  /// Asks on the terminal when there is one; without a terminal, or when `CI` is set, the answer is no.
  public static let terminal: @Sendable (String) -> Bool = { question in
    guard isatty(STDIN_FILENO) != 0, isatty(STDERR_FILENO) != 0,
          ProcessInfo.processInfo.environment["CI"] == nil else { return false }
    fputs("\n⚠︎ \(question) [y/N] ", stderr)
    guard let line = readLine() else { return false }
    return ["y", "yes"].contains(line.trimmingCharacters(in: .whitespaces).lowercased())
  }
  public static let decline: @Sendable (String) -> Bool = { _ in false }
}

// MARK: - The guarded driver

/// Wraps a driver. Everything but UI actions is passed straight through.
public final class GuardedDriver: DeviceDriver, @unchecked Sendable {
  public let base: DeviceDriver
  public let guardian: RuleGuard
  public let log: GuardLog
  private let confirm: @Sendable (String) -> Bool
  private let lock = NSLock()
  private var lastTree: UITree?
  private var lastTapped: UIElement?

  /// Discovery's limits: no swipe or page scroll that starts on a list row or cell, no typing or return key on a live
  /// sign-in screen, and no tap that leaves the app or starts a live sign-in. Off for authored playbooks, where a person asked for the step.
  private let discovering: Bool
  /// With `discovering`: up and down are fine on a list. A finger moving that way can't swipe a row away; sideways still can.
  private let scrolling: Bool

  public init(_ base: DeviceDriver, rules: [ForbiddenRule], log: GuardLog = GuardLog(), discovering: Bool = false, scrolling: Bool = false,
              confirm: @escaping @Sendable (String) -> Bool = GuardConfirm.terminal) {
    self.base = base; self.guardian = RuleGuard(rules: rules); self.log = log; self.confirm = confirm; self.discovering = discovering; self.scrolling = scrolling
  }

  public func foregroundApp() async -> String? { await base.foregroundApp() }
  public func permissionRequester() async -> String? { await base.permissionRequester() }
  public func appName(_ appId: String) async -> String? { await base.appName(appId) }
  public func crashReport(_ appId: String) async -> CrashReport? { await base.crashReport(appId) }

  private func discoveryRefusal(_ action: DeviceAction, _ tree: UITree?) -> String? {
    guard discovering else { return nil }
    switch action {
    case let .swipe(from, to, _):
      if scrolling, abs(to.y - from.y) > abs(to.x - from.x) { return nil }
      guard let tree else { return "a swipe with no screen to judge it by" }
      return tree.elements.contains { $0.frame.contains(from) && TouchRules.isRowLike($0, screen: tree.screenSize) }
        ? "a swipe starting on a list row or cell, unless the step names it: I swipe left on \"X\"" : nil
    case let .scroll(direction):
      if scrolling, ["up", "down"].contains(direction.lowercased()) { return nil }
      guard let tree else { return "a scroll with no screen to judge it by" }
      return direction.lowercased() == "down" && TouchRules.gestureIsSafe("scroll down", tree)
        ? nil : "a scroll starting on a list row or cell"
    case .typeText, .pressKey:
      if scrolling, case let .typeText(ref?, _) = action, let e = tree?.element(ref), InputFields.isPayment(e, in: tree) { return "typing payment details" }
      if case .pressKey(let k) = action, k.lowercased() == "back" || k.lowercased() == "home" { return nil }
      guard let why = tree.flatMap(TouchRules.liveSignIn) else { return nil }
      return "typing on a live sign-in screen (\(why))"
    case let .tapElement(ref), let .longPress(ref):
      guard let tree, let e = tree.element(ref), !InputFields.fieldRoles.contains(e.role) else { return nil }
      return TouchRules.leadsOutside(e, in: tree).map { "tapping \"\(e.label ?? "")\" (\($0))" }
    default: return nil
    }
  }

  /// Where this run's `guard.jsonl` goes; called by the runner once it knows the run folder.
  public func attachLog(_ url: URL) { log.attach(url) }

  public var info: DeviceInfo { base.info }
  public func launch(appId: String, resetState: Bool, arguments: [String]) async throws {
    lock.withLock { lastTree = nil; lastTapped = nil }
    try await base.launch(appId: appId, resetState: resetState, arguments: arguments)
  }
  public func launch(appId: String, resetState: Bool, arguments: [String], environment: [String: String]) async throws {
    lock.withLock { lastTree = nil; lastTapped = nil }
    try await base.launch(appId: appId, resetState: resetState, arguments: arguments, environment: environment)
  }
  public func terminate(appId: String) async throws { try await base.terminate(appId: appId) }
  public func screenshot() async throws -> Screenshot { try await base.screenshot() }
  public func waitForSettle(quietMs: Int, timeoutMs: Int) async throws -> Double { try await base.waitForSettle(quietMs: quietMs, timeoutMs: timeoutMs) }
  public func openURL(_ url: String) async throws { try await base.openURL(url) }

  public func snapshot() async throws -> UITree {
    let t = try await base.snapshot()
    lock.withLock { lastTree = t }
    return t
  }

  public func perform(_ action: DeviceAction, in tree: UITree?) async throws -> ActionOutcome {
    let known = tree ?? lock.withLock { lastTree }
    if let why = discoveryRefusal(action, known) {
      throw StepFailure(deviation: .unexpectedScreen, message: "discovery does not do \(why). Nothing was sent to the device", blocked: true)
    }
    var targets = self.targets(of: action, in: known)
    // What a swipe on a row can set off is what its hidden buttons do, and those say so only once they show.
    if case .swipeRow = action, let row = targets.first {
      targets += ["Delete", "Remove", "Archive"].map { UIElement(ref: row.ref, role: "button", label: $0, frame: row.frame) }
    }
    var verdict: (decision: GuardDecision, rule: ForbiddenRule?, target: UIElement?) = (.allowed, nil, nil)
    for t in targets {
      // Discovery taps text that acts like a control, so a rule for buttons has to cover it.
      let r = guardian.check(action, target: discovering ? TouchRules.judged(t) : t)
      if r.decision == .denied { verdict = (r.decision, r.rule, t); break }
      if r.decision == .confirmed, verdict.decision == .allowed { verdict = (r.decision, r.rule, t) }
    }
    if let rule = verdict.rule, let target = verdict.target {
      var decision = verdict.decision
      let what = "\(target.role) \"\(target.label ?? target.identifier ?? "")\""
      if decision == .confirmed {
        decision = confirm("The rule \"\(rule.pattern)\" (\(rule.reason)) matches \(what). Do it anyway?") ? .confirmed : .declined
      }
      log.append(GuardRecord(at: Date(), action: action, targetLabel: target.label ?? target.identifier, targetRole: target.role,
                             decision: decision, rule: rule.pattern, reason: rule.reason))
      if decision == .denied || decision == .declined {
        let why = decision == .denied ? "a deny rule" : "a rule that needs confirmation, which was declined"
        throw StepFailure(deviation: .unexpectedScreen,
                          message: "blocked by safety rule \"\(rule.pattern)\" (\(rule.source ?? "rules"): \(rule.reason)): \(what) matches \(why). Nothing was sent to the device",
                          blocked: true)
      }
    }
    if case .tapElement = action, let t = targets.first { lock.withLock { lastTapped = t } }
    if case .tapPoint = action, let t = targets.last { lock.withLock { lastTapped = t } }
    return try await base.perform(action, in: tree)
  }

  /// The elements an action will hit. A point resolves to everything under it in the last tree (conservative: a
  /// containing element that matches a rule blocks too); typing into the focused field uses the last tapped element.
  private func targets(of action: DeviceAction, in tree: UITree?) -> [UIElement] {
    switch action {
    case let .tapElement(ref), let .clearText(ref), let .longPress(ref): return tree?.element(ref).map { [$0] } ?? []
    case let .swipeRow(ref, _):
      guard let tree, let e = tree.element(ref) else { return [] }
      let middle = Point(x: e.frame.midX, y: e.frame.midY)
      return [e] + tree.elements.filter { $0.ref != ref && $0.frame.contains(middle) && TouchRules.isRowLike($0, screen: tree.screenSize) }
    case let .typeText(ref, _):
      if let ref { return tree?.element(ref).map { [$0] } ?? [] }
      return lock.withLock { lastTapped }.map { [$0] } ?? []
    case let .tapPoint(p): return tree?.elements.filter { $0.frame.contains(p) } ?? []
    case let .swipe(from, _, _): return tree?.elements.filter { $0.frame.contains(from) } ?? []
    default: return []
    }
  }
}

// MARK: - Where the rules come from

public enum GuardRules {
  /// Built-ins, then `.suite/discovery.yaml` `forbidden`, then `policy.deny_actions` in `.suite/tools.yaml`, found by
  /// walking up from the playbook. A rule whose pattern is already present keeps its first source.
  public static func load(playbook: URL, toolsPath: String? = nil) throws -> [ForbiddenRule] {
    var rules = BuiltinGuardRules.rules + EngineGovernance.orgRules
    if let d = try DiscoveryFile.find(from: playbook), let answers = try DiscoveryFile.load(d) {
      rules += DiscoveryFile.rules(from: answers)
    }
    let tools = toolsPath.map { URL(fileURLWithPath: $0) } ?? DiscoveryFile.findFile(".suite/tools.yaml", from: playbook)
    if let tools { rules += try DiscoveryFile.denyActions(in: tools) }
    var seen = Set<String>()
    return rules.filter { seen.insert($0.pattern.lowercased() + "|" + $0.effect.rawValue).inserted }
  }
}
