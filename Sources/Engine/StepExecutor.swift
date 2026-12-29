// Runs one step: resolve it through the lanes, act (or check), settle, and report what happened.
import Foundation
import ModelKit
import PlaybookKit
import UnderstudyCore

/// Timing knobs. Defaults follow docs/development/architecture.md; tests shrink them.
public struct EngineTiming: Sendable {
  public var quietMs = 250
  public var settleTimeoutMs = 5000
  /// How long an assertion may take to become true (an alert that is still animating in).
  public var assertWindowMs = 3000.0
  /// How long to wait for a target that isn't on screen yet.
  public var resolveWindowMs = 3000.0
  public var pollMs = 200
  /// How long a system prompt may take to come up after a run that ends with an action.
  public var latePromptMs = 2000.0
  /// A tree younger than this is reused by the next step instead of walking the screen again.
  public var treeReuseMs = 1500.0
  public init() {}
}

struct StepFailure: Error {
  var status: Status = .failed
  var deviation: DeviationKind
  var message: String
  /// The safety rails stopped the action: the step fails as it is, is never retried or healed, and memory is left alone.
  var blocked = false
  static func infrastructure(_ m: String) -> StepFailure { StepFailure(status: .error, deviation: .infrastructure, message: m) }
}

/// A planned action plus the locator it was bound to on the screen where it was decided.
struct BoundAction { var planned: PlannedAction; var locator: Locator?; var relativePoint: Point? }

enum Resolution {
  case act([BoundAction], Lane, by: String, memory: DecisionMemory.Hit?)
  case check(Assertion, Lane, by: String, memory: DecisionMemory.Hit?)
  /// A model described actions, but the step also states an outcome: do them, then judge the statement.
  case actThenCheck([BoundAction], Assertion, Lane, by: String)
  case unresolved(String)
}

/// Everything that stays constant during a run, and the little that changes between steps.
final class RunState: @unchecked Sendable {
  let device: DeviceDriver
  let lanes: Lanes
  let memory: DecisionMemory?
  let request: RunRequest
  let playbook: Playbook
  let data: TemplateData
  let timing: EngineTiming
  let appId: String
  let log: (String, String) -> Void
  let interruptions: InterruptionPolicy
  let runDir: URL?                   // where screenshots of pop-ups go; nil when no evidence is wanted
  let appMap: AppMapStore?
  let proposals: ProposalStore?
  private var popupShots = 0

  var typedSecret = false

  func permitsModelImage(_ tree: UITree) -> Bool {
    if request.allowSensitiveScreenshots == true { return true }
    // Refs can change after a redraw. Treat every remaining input as potentially the one we typed into.
    return !tree.elements.contains { e in
      (e.role == "secureTextField" && !(e.value ?? "").isEmpty)
        || (typedSecret && ElementResolver.textRoles.contains(e.role))
        || data.containsSecretValue(e.value) || data.containsSecretValue(e.label)
    }
  }

  var tree: UITree?
  var treeAt = 0.0
  private var warmed = false
  /// Screens (with the step) on which the tree model already found nothing in this run: asking again gets the same answer.
  var treeAbstained: Set<String> = []
  private var waitedForControls = false
  var launchIsFresh = false          // the runner launched the app and nothing has touched it since
  var launchMs = 0.0                 // how long the latest launch took, until the app was ready and quiet
  var usedKeys: [MemoryKey] = []     // entries this scenario replayed
  var learnedKeys: [MemoryKey] = []  // entries this scenario learned from a model
  var seenNow: [String: (sketch: ScreenSketch, screenId: String?)] = [:]   // how the screens of replayed entries look now
  var lastActedOn: ScreenSketch?     // the screen the latest acting step of this scenario worked on
  /// Front-matter `launch:`, placeholders filled.
  var launchArguments: [String] = []
  var launchEnvironment: [String: String] = [:]
  /// Called after a launch that wiped the app's data (cached prerequisites no longer hold).
  var onReset: (() -> Void)?

  init(device: DeviceDriver, lanes: Lanes, memory: DecisionMemory?, request: RunRequest, playbook: Playbook,
       data: TemplateData, timing: EngineTiming, appId: String,
       interruptions: InterruptionPolicy = InterruptionPolicy(), runDir: URL? = nil, appMap: AppMapStore? = nil,
       proposals: ProposalStore? = nil, log: @escaping (String, String) -> Void) {
    self.device = device; self.lanes = lanes; self.memory = memory; self.request = request; self.playbook = playbook
    self.data = data; self.timing = timing; self.appId = appId; self.log = log
    self.interruptions = interruptions; self.runDir = runDir; self.appMap = appMap; self.proposals = proposals
  }

  /// Presses `button` of a pop-up, after taking a picture of it.
  func close(_ popup: Popup, _ button: UIElement, _ action: InterruptionPolicy.Action, rule: String, on seen: UITree) async throws -> Interruption {
    var picture: String?
    if let runDir {
      popupShots += 1
      let path = String(format: "steps/popup-%02d.png", popupShots)
      do {
        let shot = try await device.screenshot()
        try FileManager.default.createDirectory(at: runDir.appendingPathComponent("steps"), withIntermediateDirectories: true)
        try shot.png.write(to: runDir.appendingPathComponent(path))
        picture = path
      } catch { log("warn", "no screenshot of the pop-up \"\(popup.title)\": \(error)") }
    }
    let label = button.label ?? ""
    let outcome: ActionOutcome
    do { outcome = try await device.perform(.tapElement(ref: button.ref), in: seen) } catch {
      throw StepFailure.infrastructure("the device driver failed: \(error)")
    }
    tree = nil; launchIsFresh = false
    guard outcome.ok else {
      throw StepFailure(deviation: .unexpectedScreen, message: "\(popup.inTheWay). Tapping \"\(label)\" failed: \(outcome.error ?? "no reason given")")
    }
    log("warn", "closed a pop-up nobody asked for: \"\(popup.title)\" with \"\(label)\" (\(rule))")
    _ = await settle()
    return Interruption(title: data.mask(popup.title), text: data.mask(popup.text), action: action.rawValue,
                        button: data.mask(label), rule: data.mask(rule), screenshotPath: picture)
  }

  func snapshot() async throws -> UITree {
    var last: Error?
    for attempt in 0..<2 {
      if attempt > 0 { try await Task.sleep(nanoseconds: 300_000_000) }
      do {
        let t = try await device.snapshot()
        tree = t; treeAt = Clock.monoMs()
        return t
      } catch { last = error }
    }
    throw StepFailure.infrastructure("could not read the screen: \(last.map { "\($0)" } ?? "unknown error")")
  }
  func currentTree() async throws -> UITree {
    if let t = tree, Clock.monoMs() - treeAt < timing.treeReuseMs { return t }
    return try await snapshot()
  }
  func settle() async -> Double? {
    do { return try await device.waitForSettle(quietMs: timing.quietMs, timeoutMs: timing.settleTimeoutMs) } catch {
      log("warn", "settle detection failed: \(error)"); return nil
    }
  }
  func launch(reset: Bool) async throws {
    tree = nil
    let t0 = Clock.monoMs()
    do {
      try await device.launch(appId: appId, resetState: reset, arguments: launchArguments, environment: launchEnvironment)
      if reset { onReset?() }
    } catch let e as UnderstudyError where e.code == UnderstudyError.appStopped {
      throw StepFailure(deviation: .appStopped, message: e.message)
    } catch {
      throw StepFailure.infrastructure("could not launch \(appId): \(error)")
    }
    _ = await settle()
    launchIsFresh = true; waitedForControls = false; launchMs = Clock.monoMs() - t0
    log("info", "launched \(appId) in \(Int(launchMs)) ms")
  }
  /// Starts loading the models in the background, the first time a step turns out to need one. A run that replays from
  /// memory never starts them.
  func warmModels() {
    startWarming()
  }
  /// At run start: the models are needed unless every step that is not plain rules has something in memory to replay.
  func warmIfAnyStepLacksMemory(_ scenarios: [PlaybookScenario]) {
    guard !request.expectZeroModelCalls, lanes.warmUp != nil else { return }
    var lacking = !request.useMemory || memory == nil
    if !lacking, let memory {
      let platform = device.info.platform
      lacking = scenarios.contains { sc in
        let name = data.engineText(sc.name)
        return sc.steps.contains { st in
          let step = data.engineStep(st)
          if HeuristicDecider.reads(step.text) { return false }
          let wording = [step.text] + (step.docString.map { [$0] } ?? []) + (step.dataTable ?? []).map { "| " + $0.joined(separator: " | ") + " |" }
          return !memory.knows(scenario: name, keyword: step.effectiveKeyword, step: wording.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), platform: platform)
        }
      }
    }
    if lacking { startWarming() }
  }
  private func startWarming() {
    guard !warmed, !request.expectZeroModelCalls, let warmUp = lanes.warmUp else { return }
    warmed = true
    let log = log
    Task.detached(priority: .utility) {
      let t0 = Clock.monoMs()
      do { try await warmUp(); log("debug", "the vision model was ready after \(Int(Clock.monoMs() - t0)) ms") } catch { log("warn", "the vision model could not be loaded ahead: \(error)") }
    }
  }

  /// A settled screen can still be an app that is starting. Something decided on it would be a point with no name, so a
  /// recording waits until a control is there and the elements have stopped changing.
  ///
  /// True when the screen turned out different from `seen`, so whatever was decided on it must be decided again. Once per launch.
  func wasStillStarting(_ seen: UITree) async -> Bool {
    guard launchIsFresh, !waitedForControls, request.recordMemory else { return false }
    waitedForControls = true
    let end = Clock.monoMs() + Double(timing.settleTimeoutMs)
    var before: String? = seen.signature()
    repeat {
      guard let t = try? await device.snapshot() else { return false }
      let ready = t.elements.contains { ElementResolver.hittableRoles.contains($0.role) && !(($0.label ?? "") + ($0.identifier ?? "")).isEmpty }
      let signature = t.signature()
      if ready, signature == before { tree = t; treeAt = Clock.monoMs(); return signature != seen.signature() }
      before = signature
      try? await Task.sleep(nanoseconds: UInt64(timing.pollMs) * 1_000_000)
    } while Clock.monoMs() < end && !Task.isCancelled
    return false
  }

  func pause() async throws { try await Task.sleep(nanoseconds: UInt64(timing.pollMs) * 1_000_000) }
}

/// A change worth a person's decision. The runner adds where and when, and the pictures.
struct ProposalDraft {
  var id: String
  var kind: ChangeKind
  var summary: String
  var before: String?
  var after: String?
  var memoryKey: String
  var playbookEdit: String?
}

final class StepExecutor {
  private let s: RunState
  private let step: PlaybookStep         // secrets as tokens
  private let display: String
  private let scenario: String
  private let history: [String]
  private let upcoming: [PlaybookStep]
  private let trace = UsageTrace()

  // Filled in as the step progresses, so a failure still reports everything that happened.
  private(set) var lane: Lane?
  private(set) var resolvedBy: String?
  private(set) var actions: [PlannedAction] = []
  private(set) var outcomes: [ActionOutcome] = []
  private(set) var models: [ModelUsage] = []
  private(set) var settleMs: Double?
  private(set) var message: String?
  private(set) var memoryHit = false
  /// An expected outcome was checked and holds. A Given only describes the starting point, so it doesn't count.
  private(set) var asserted = false
  private var checked = false
  private(set) var interruptions: [Interruption] = []
  private var brokenLane = false        // a model this step could have used didn't answer
  private(set) var change: ChangeClassification?
  /// The step worked only by acting differently from what is approved. Never true for a check.
  private(set) var pendingReview = false
  private(set) var draft: ProposalDraft?
  private var checking = false          // the step turned out to be a check
  private var finding: ChangeClassifier.Finding?   // what the rules say about the screen the target is missing from
  private var actedOn: ScreenSketch?

  init(state: RunState, step: PlaybookStep, display: String, scenario: String, history: [String], upcoming: [PlaybookStep] = []) {
    s = state; self.step = step; self.display = display; self.scenario = scenario; self.history = history; self.upcoming = upcoming
  }

  func run() async throws {
    defer { models += trace.drain() }
    if let c = ControlStep.parse(step.text) {
      try await control(c)
      asserted = checked && step.effectiveKeyword != .given
      return
    }
    try await UsageTrace.$current.withValue(trace) {
      do {
        try await execute()
        // What was done may have ended the app. The step that did it should say so, not the next one.
        if !outcomes.isEmpty, let gone = await s.absenceNow([.notRunning]) { throw gone }
      } catch var f as StepFailure {
        // Whatever went wrong, an app that has gone is the reason.
        if !f.blocked, ![.appStopped, .appNotInFront].contains(f.deviation), !Task.isCancelled, let gone = await s.absenceNow() { f = gone }
        await explain(f)
        throw f
      }
    }
    if let actedOn { s.lastActedOn = actedOn }
    if checked { write(when: s.request.recordMemory) { try s.memory?.noteHeld(key(MemoryKey.anyScreen)) } }
    asserted = checked && step.effectiveKeyword != .given
  }

  // MARK: Repeat, until, only if

  private func control(_ c: ControlStep) async throws {
    let shown = ControlStep.parse(display)          // the same step with secrets masked, for messages
    switch c {
    case let .times(text, n):
      var words = text
      if case let .times(t, _)? = shown { words = t }
      for i in 1...n { try await inside(text, words, "time \(i) of \(n)") }
      message = "done \(n) times"
    case let .onlyIf(condition, text):
      var words = text
      if case let .onlyIf(_, t)? = shown { words = t }
      // An optional screen may still be on its way. Waiting is all that is done about it: nothing here can fail.
      if try await holds(condition, within: s.timing.assertWindowMs / 2) {
        try await inside(text, words, "the condition holds")
        message = "the condition held, so it was done"
      } else { message = "the condition did not hold, so nothing was done" }
    case let .until(text, goal, limit):
      var words = text
      if case let .until(t, _, _)? = shown { words = t }
      var n = 0, still = 0
      while try await !holds(goal, within: n == 0 ? 0 : s.timing.assertWindowMs / 4) {
        guard n < limit else { throw StepFailure(deviation: .assertionFailed, message: "done \(n) times, and it still does not hold: \(s.data.mask(goal))") }
        let before = try await s.currentTree().contentDigest()
        try await inside(text, words, "round \(n + 1)")
        n += 1
        // The end of a list: another ten swipes would change nothing.
        still = try await s.currentTree().contentDigest() == before ? still + 1 : 0
        guard still < 3 else { throw StepFailure(deviation: .assertionFailed, message: "the screen stopped changing after \(n) times, and it does not hold: \(s.data.mask(goal))") }
      }
      checked = true
      message = n == 0 ? "it held already, so nothing was done" : "it held after \(n == 1 ? "1 time" : "\(n) times")"
    }
  }

  /// One ordinary step, with its lanes, guard and memory. What it did is added to this step.
  private func inside(_ text: String, _ words: String, _ which: String) async throws {
    try Task.checkCancellation()
    var one = step
    one.text = text
    let e = StepExecutor(state: s, step: one, display: words, scenario: scenario, history: history, upcoming: upcoming)
    defer {
      lane = e.lane ?? lane; resolvedBy = e.resolvedBy ?? resolvedBy
      actions += e.actions; outcomes += e.outcomes; models += e.models; interruptions += e.interruptions
      settleMs = e.settleMs.map { $0 + (settleMs ?? 0) } ?? settleMs
      memoryHit = memoryHit || e.memoryHit; pendingReview = pendingReview || e.pendingReview
      change = e.change ?? change; draft = e.draft ?? draft
    }
    do { try await e.run() } catch var f as StepFailure {
      f.message = "\(which): \(f.message)"
      throw f
    }
  }

  private func holds(_ condition: String, within ms: Double) async throws -> Bool {
    guard let a = ControlStep.assertion(condition) else { return false }
    let real = s.data.map(a, s.data.reveal), deadline = Clock.monoMs() + ms
    var tree = try await s.ofTheApp(try await s.currentTree())
    while true {
      if DeterministicCheck.run(real, tree)?.passed == true { return true }
      guard Clock.monoMs() < deadline else { return false }
      try await s.pause()
      tree = try await s.ofTheApp(try await s.snapshot())
    }
  }

  private func execute() async throws {
    var useMemory = s.request.useMemory
    var deadline = Clock.monoMs() + s.timing.resolveWindowMs
    var attempts = 0
    while true {
      brokenLane = false
      var tree = try await s.currentTree()
      if tree.absence != nil {
        // Starting the app is the one thing that can be done without it.
        if await startsTheApp(tree) { s.launchIsFresh = false } else { tree = try await s.ofTheApp(tree) }
      }
      // A step that tells nobody to do anything may be a check. Then the app's own messages must stay until it was made.
      let mayBeCheck = !StepWording.instructs(step.text)
      while try await clearedPopup(on: tree, mayBeCheck ? .undecided : .acting) {
        tree = try await s.currentTree()
        deadline = Clock.monoMs() + s.timing.resolveWindowMs
        attempts = 0
      }
      let r = try await resolve(tree, useMemory: useMemory)
      // A model's answer about a screen that was still coming up would be a point with no name: ask again on the real one.
      if case let .act(_, l, _, _) = r, isModel(l), await s.wasStillStarting(tree) { continue }
      attempts += 1
      if mayBeCheck {
        if case .check = r {} else if try await clearedPopup(on: tree, .acting) {
          deadline = Clock.monoMs() + s.timing.resolveWindowMs
          attempts = 0
          continue
        }
      }
      switch r {
      case let .act(bound, lane, by, hit):
        let approved = hit.map { [$0.entry] } ?? self.approved(on: tree)
        let same = hit?.entry ?? approved.first { agrees($0, with: bound) }
        if !isModel(lane), let same, isDisabledNow(same, bound, tree) {
          guard Clock.monoMs() < deadline else {
            finding = .init(.regression, 0.85, "disabled", "\(describe(bound)) is disabled, and it was not before")
            throw StepFailure(deviation: .actionFailed, message: "\(describe(bound)) is disabled")
          }
          try await s.pause(); _ = try await s.snapshot()
          continue
        }
        if hit == nil, same == nil, let old = approved.first {
          let target = bound.first?.planned.ref.flatMap { tokenised(tree).element($0) }
          try await heal(bound, lane, by, insteadOf: old, among: approved, ChangeClassifier.picked(target, insteadOf: old, on: tokenised(tree)), on: tree)
          return
        }
        note(lane, by, hit)
        if let hit { compare(hit, on: tree) }
        do { try await perform(bound, decidedOn: tree) } catch let f as StepFailure {
          if f.blocked { throw f }
          // A pop-up that came up between looking and tapping: nothing has happened yet, so start the step over.
          if f.deviation != .infrastructure, !outcomes.contains(where: \.ok) {
            let now = try await s.snapshot()
            if try await clearedPopup(on: now, .acting) {
              actions = []; memoryHit = false; change = nil; s.usedKeys.removeAll { $0 == hit?.key }
              deadline = Clock.monoMs() + s.timing.resolveWindowMs
              continue
            }
            if let popup = Popup(now), !popup.isMeant(by: step) {
              throw StepFailure(deviation: .unexpectedScreen, message: "\(popup.inTheWay). \(f.message)")
            }
          }
          guard let hit else { throw f }
          // What memory knew no longer works. If nothing was touched yet, resolve the step afresh; the entry stays, so that
          // a different answer becomes a proposal instead of replacing it.
          guard f.deviation != .infrastructure else { throw f }
          write(when: s.request.recordMemory) { try s.memory?.markStale(hit.key, why: "replaying it failed: \(s.data.mask(f.message))") }
          guard outcomes.isEmpty else { throw f }
          s.usedKeys.removeAll { $0 == hit.key }; s.seenNow[hit.key.id] = nil
          useMemory = false; memoryHit = false; s.tree = nil; actions = []; change = nil
          s.log("info", "memory no longer matches \"\(display)\"; resolving it again")
          continue
        }
        if hit == nil || hit?.sameScreen == false { remember(bound, lane: hit?.entry.learnedFrom ?? lane, on: tree) }
        return
      case let .check(assertion, lane, by, hit):
        // An approved screen only counts as a hit once the screen has turned out to be that one.
        if hit?.key.isApprovedScreen == true { self.lane = lane; resolvedBy = by } else { note(lane, by, hit) }
        checking = true
        try await check(assertion, learnAs: hit == nil && isModel(lane) ? lane : nil, approvals: true, useMemory: useMemory)
        checked = true
        return
      case let .actThenCheck(bound, assertion, lane, by):
        note(lane, by, nil)
        try await perform(bound, decidedOn: tree, judgedAfter: assertion)
        checking = true
        // Nothing is remembered here: replaying the check alone would skip the actions.
        try await check(assertion, learnAs: nil, approvals: false, useMemory: false)
        checked = true
        return
      case let .unresolved(reason):
        // Give a screen that is still changing a chance, but don't ask a model twice about the same screen.
        let before = tree.signature()
        var changed = false
        while !changed, attempts < 4, Clock.monoMs() < deadline {
          try await s.pause()
          changed = try await s.snapshot().signature() != before
        }
        if changed { continue }
        if let f = finding, let way = f.element, f.change.kind == .insertedStep, let old = approved(on: tree).first, let rest = replay(old) {
          let on = BoundAction(planned: PlannedAction(kind: .tap, ref: way.ref, identifier: way.identifier, label: way.label), locator: locator(for: way, in: tree))
          try await heal([on] + rest, .memory, "memory, after a new screen: \(describe([on] + rest))", insteadOf: old, among: [], f, on: tree)
          return
        }
        // Without its models the run can't tell a missing element from one it failed to recognise.
        if brokenLane { throw StepFailure.infrastructure("a model this step needs is not available: \(reason)") }
        if let popup = Popup(tree), !popup.isMeant(by: step) {
          throw StepFailure(deviation: .unexpectedScreen, message: "\(popup.inTheWay). \(reason)")
        }
        throw StepFailure(deviation: .elementNotFound, message: reason)
      }
    }
  }

  /// By memory or the plain rules. No model is asked about a screen that isn't the app's.
  private func startsTheApp(_ tree: UITree) async -> Bool {
    let shown = s.data.map(tree, s.data.tokenise)
    if s.request.useMemory, let hit = s.memory?.lookup(key(shown.signature()), in: shown) { return hit.entry.actions?.first?.kind == .launch }
    let ctx = StepContext(step: step, scenario: scenario, meta: s.data.modelMeta(s.playbook.meta), tree: shown, history: history)
    guard case let .act(planned)? = try? await s.lanes.heuristic.decide(ctx).0 else { return false }
    return planned.first?.kind == .launch
  }

  private func isModel(_ l: Lane) -> Bool { l != .memory && l != .heuristic }

  private func note(_ l: Lane, _ by: String, _ hit: DecisionMemory.Hit?) {
    lane = l; resolvedBy = by
    guard let hit else { return }
    memoryHit = true
    s.usedKeys.append(hit.key)
    do { try s.memory?.noteHit(hit.key) } catch { s.log("warn", "could not update decision memory: \(error)") }
  }

  // MARK: Resolve

  private func key(_ signature: String) -> MemoryKey { Self.key(s, step, scenario, signature) }
  private static func key(_ s: RunState, _ step: PlaybookStep, _ scenario: String, _ signature: String) -> MemoryKey {
    let wording = [step.text] + (step.docString.map { [$0] } ?? []) + (step.dataTable ?? []).map { "| " + $0.joined(separator: " | ") + " |" }
    return MemoryKey(playbookId: s.playbook.meta.id, platform: s.device.info.platform, scenario: scenario, keyword: step.effectiveKeyword,
                     step: wording.joined(separator: "\n"), signature: signature)
  }

  /// Memory keys and locators are made from this form, so no secret on screen ends up in them.
  private func tokenised(_ tree: UITree) -> UITree { s.data.map(tree, s.data.tokenise) }
  private func locator(for e: UIElement, in tree: UITree) -> Locator {
    let t = tokenised(tree)
    return ElementResolver.locator(for: t.element(e.ref) ?? e, in: t)
  }

  private func resolve(_ tree: UITree, useMemory: Bool) async throws -> Resolution {
    let useMemory = useMemory && !readEveryTime
    if useMemory, let hit = s.memory?.lookup(key(tokenised(tree).signature()), in: tokenised(tree)) {
      let by = hit.sameScreen ? "memory" : "memory (learned on a similar screen)"
      if let a = hit.entry.assertion { return .check(a, .memory, by: by, memory: hit) }
      let bound = replay(hit.entry) ?? []
      return .act(bound, .memory, by: "\(by): \(describe(bound))", memory: hit)
    }

    finding = nil
    // Used before and waiting for a person: no model needed, but it goes through the same gate as the first time.
    if useMemory, step.effectiveKeyword != .then, let e = s.memory?.pendingDecision(key(tokenised(tree).signature()), in: tokenised(tree)), let bound = replay(e) {
      return .act(bindRefs(bound, tree), .memory, by: "pending proposal: \(describe(bound))", memory: nil)
    }

    let shown = s.data.map(tree, s.data.tokenise)      // what deciders see: no secret values
    let ctx = StepContext(step: step, scenario: scenario, meta: s.data.modelMeta(s.playbook.meta), tree: shown, history: history)
    var reasons: [String] = []

    // L0h
    do {
      let (intent, _) = try await s.lanes.heuristic.decide(ctx)
      switch intent {
      case let .act(planned) where !planned.isEmpty:
        if let b = bind(planned, tree) { return .act(b, .heuristic, by: "heuristic: \(describe(b))", memory: nil) }
        reasons.append("nothing on screen matches \(describe(planned))")
      case .act: reasons.append("the step needs no action that could be identified")
      case let .assert(a): return .check(a, .heuristic, by: "heuristic: \(a.kind.rawValue)", memory: nil)
      case let .unsupported(reason): reasons.append(reason)
      }
    } catch { reasons.append("heuristic lane: \(error)") }

    if readEveryTime { return .unresolved(reasons.joined(separator: "; ")) }

    // An outcome needs no action, so no decider is asked for one. Without a judge it can't be confirmed, and the check says so.
    if isOutcome {
      return .check(Assertion(kind: .freeform, statement: step.text), .judge, by: "judge: \(s.lanes.judge?.name ?? "none")", memory: nil)
    }
    // If the rules can tell why the target isn't there, a model could only find something else to tap.
    if useMemory, step.effectiveKeyword != .then, let old = approved(on: tree).first, Popup(tree)?.isMeant(by: step) != true {
      let f = ChangeClassifier.missing(situation(old, tree))
      switch f.change.kind {
      case .insertedStep, .removedStep, .preconditionMissing: finding = f
      case .regression where f.change.classifier == "rule: no effect": finding = f
      default: break
      }
      if finding != nil { return .unresolved((reasons + [f.change.reason]).joined(separator: "; ")) }
    }
    s.warmModels()
    // L1
    if let tree1 = s.lanes.tree, !skipsTreeModel(tree) {
      let before = brokenLane
      if let r = try await ask(tree1, .tree, ctx, tree, &reasons) { return r }
      if brokenLane == before { s.treeAbstained.insert(abstainKey(tree)) }
    }
    // L2
    if let v = s.lanes.vision, let r = try await look(v, tree, &reasons) { return r }
    // L4
    if let p = s.lanes.planner, let r = try await ask(p, .planner, ctx, tree, &reasons) { return r }

    // A statement nobody could parse still has an answer: ask the judge.
    if let j = s.lanes.judge, step.effectiveKeyword == .then || step.effectiveKeyword == .given, StepLanguage.readsAsState(step.text) {
      return .check(Assertion(kind: .freeform, statement: step.text), .judge, by: "judge: \(j.name)", memory: nil)
    }
    let hint = s.lanes.hasModelDecider ? "" : " (no model lane is enabled under policy \(s.request.policy.rawValue))"
    return .unresolved(reasons.joined(separator: "; ") + hint)
  }

  private func abstainKey(_ tree: UITree) -> String { tokenised(tree).signature() + "\n" + step.text }

  /// The tree model reads names, and a step that describes a look has none to read; and asking again on the screen where it
  /// already found nothing is the same question. Only when the look model is there to take over.
  private func skipsTreeModel(_ tree: UITree) -> Bool {
    if s.treeAbstained.contains(abstainKey(tree)) { s.log("debug", "skipped the tree model: it found nothing on this screen before"); return true }
    guard s.lanes.vision != nil, StepLanguage.isPointable(step.text), StepLanguage.typedText(step.text) == nil,
          StepLanguage.quotedTarget(step.text) == nil, StepLanguage.dependsOnLooks(step.text) else { return false }
    s.log("debug", "skipped the tree model: the step describes a look")
    return true
  }

  private var isOutcome: Bool { step.effectiveKeyword == .then && StepLanguage.statesOutcomeOnly(step.text) }

  /// What a model wants done. If the step also says what must be true afterwards, acting is only half of it.
  private func acting(_ bound: [BoundAction], _ l: Lane, _ provider: String, _ reasons: inout [String]) -> Resolution? {
    let by = "\(provider): \(describe(bound))"
    guard StepWording.instructsAndStatesOutcome(step.text) else { return .act(bound, l, by: by, memory: nil) }
    guard s.lanes.judge != nil else { reasons.append("the step states an outcome, and no judge is enabled to check it"); return nil }
    return .actThenCheck(bound, Assertion(kind: .freeform, statement: step.text), l, by: by)
  }

  /// Asks a model decider and applies the guard rails: an assertion can't be satisfied by acting, nor an action by looking.
  private func ask(_ d: StepDecider, _ l: Lane, _ ctx: StepContext, _ tree: UITree, _ reasons: inout [String]) async throws -> Resolution? {
    try guardModelCall(d.name)
    let t0 = Clock.monoMs()
    let intent: StepIntent
    do {
      let (i, usage) = try await d.decide(ctx)
      models.append(usage); intent = i
    } catch {
      try checkProviderCancellation(error)
      brokenLane = true
      models.append(ModelUsage(provider: d.name, lane: l, latencyMs: Clock.monoMs() - t0))
      reasons.append("\(d.name): \(error)")
      return nil
    }
    let provider = models.last?.provider ?? d.name
    let statement = Assertion(kind: .freeform, statement: step.text)
    switch intent {
    case let .act(planned) where !planned.isEmpty:
      if isOutcome {
        // Doing what should have happened by itself would turn a broken app into a pass.
        guard s.lanes.judge != nil else { reasons.append("\(provider) proposed an action for an expected outcome"); return nil }
        return .check(statement, l, by: "judge (\(provider) proposed an action for an expected outcome)", memory: nil)
      }
      if let bound = bind(repairSecrets(planned), tree) { return acting(bound, l, provider, &reasons) }
      reasons.append("\(provider) chose \(describe(planned)), which is not on screen")
    case .act: reasons.append("\(provider) proposed no action")
    case let .assert(a):
      if StepWording.instructs(step.text) || step.effectiveKeyword == .when && !StepLanguage.readsAsAssertion(step.text) {
        reasons.append("\(provider) read an action step as a check")
      } else { return .check(a, l, by: "\(provider): \(a.kind.rawValue)", memory: nil) }
    case let .unsupported(reason): reasons.append("\(provider): \(reason)")
    }
    return nil
  }

  private func look(_ v: VisionGrounder, _ tree: UITree, _ reasons: inout [String]) async throws -> Resolution? {
    if isOutcome { return nil }
    let typed = StepLanguage.typedText(step.text)
    guard typed != nil || StepLanguage.isPointable(step.text) else { return nil }
    guard s.permitsModelImage(tree) else {
      reasons.append("vision skipped because the screen may contain a secret")
      return nil
    }
    try guardModelCall(v.name)
    let t0 = Clock.monoMs()
    let point: Point?, confirmed: Bool
    let reveal = s.data.reveal
    do {
      let shot = try await s.device.screenshot()
      let (p, usage) = try await v.ground(instruction: step.text, screenshot: shot, screenSize: tree.screenSize)
      models.append(usage); point = p
      let under = p.flatMap { ElementResolver.name(at: $0, in: tree) }
      let asked = typed.flatMap { t in step.text.range(of: t).map { step.text.replacingCharacters(in: $0, with: " ") } } ?? step.text
      if p == nil || under.map({ NameCheck.fits(step: reveal(asked), name: $0) }) == true {
        confirmed = true
      } else if let (yes, more) = try await v.confirms(usage, instruction: step.text, screenshot: shot) {
        models.append(more); confirmed = yes
      } else { confirmed = true }
    } catch {
      try checkProviderCancellation(error)
      brokenLane = true
      models.append(ModelUsage(provider: v.name, lane: .vision, latencyMs: Clock.monoMs() - t0))
      reasons.append("\(v.name): \(error)")
      return nil
    }
    let provider = models.last?.provider ?? v.name
    guard let p = point, p.x >= 0, p.y >= 0, p.x <= tree.screenSize.x, p.y <= tree.screenSize.y else {
      reasons.append("\(provider) could not find it on the screenshot"); return nil
    }
    guard confirmed else {
      reasons.append("\(provider) says the target is not on screen"); return nil
    }
    let hit = ElementResolver.element(at: p, in: tree)
    // The grounding model always points at something, also when the target isn't there. A named target has to be what is
    // under the point, or be readable there.
    if let target = StepLanguage.quotedTarget(step.text).map(s.data.reveal) {
      if hit != nil, let other = ElementResolver.name(at: p, in: tree) {
        // A field is often named differently from how a step calls it, so typing is left to the confirmation above.
        if typed == nil, !NameCheck.fits(step: target, name: other) { reasons.append("\"\(target)\" is not on screen (\(provider) pointed at \"\(other)\" instead)"); return nil }
      } else if hit == nil, !(await readable(target, at: p)) {
        // Nothing that can be tapped is there (a heading that shares a word with the target is no control): the text
        // has to be readable at the point.
        reasons.append("\"\(target)\" is not on screen (\(provider) pointed at a spot with no such control)"); return nil
      }
    }
    let loc = hit.map { locator(for: $0, in: tree) }
    let rel = Point(x: p.x / max(tree.screenSize.x, 1), y: p.y / max(tree.screenSize.y, 1))
    var bound = [BoundAction(planned: PlannedAction(kind: .tap, ref: hit?.ref, identifier: hit?.identifier, label: hit?.label, point: p),
                             locator: loc, relativePoint: hit == nil ? rel : nil)]
    if let typed {
      if let hit, ElementResolver.textRoles.contains(hit.role) {
        bound = [BoundAction(planned: PlannedAction(kind: .type, ref: hit.ref, identifier: hit.identifier, label: hit.label, text: typed), locator: loc)]
      } else {
        bound.append(BoundAction(planned: PlannedAction(kind: .type, text: typed)))
      }
    }
    return acting(bound, .vision, provider, &reasons)
  }

  /// Whether OCR reads `text` where a model pointed: for screens the tree says nothing about.
  private func readable(_ text: String, at p: Point) async -> Bool {
    guard let shot = try? await s.device.screenshot(), let lines = try? await OCR.read(shot) else { return false }
    return OCRAnchors.find(text, in: lines).contains { $0.frame.insetBy(-16).contains(p) }
  }

  private func guardModelCall(_ name: String) throws {
    if s.request.expectZeroModelCalls {
      throw StepFailure.infrastructure("this step needs \(name), but the run was started expecting zero model calls")
    }
  }

  /// A model that retyped or dropped the secret token still types the secret, as the step asked.
  private func repairSecrets(_ planned: [PlannedAction]) -> [PlannedAction] {
    let tokens = s.data.secretTokens(in: step.text)
    let typing = planned.indices.filter { planned[$0].kind == .type }
    guard tokens.count == 1, typing.count == 1, s.data.secretTokens(in: planned[typing[0]].text ?? "").isEmpty else { return planned }
    var p = planned
    p[typing[0]].text = tokens[0]
    return p
  }

  private static func needsElement(_ k: PlannedAction.Kind) -> Bool { [.tap, .longPress, .swipeRow, .type, .clear].contains(k) }

  /// Ties each action to a concrete element. Nil when the first one's target isn't on screen; later targets may
  /// legitimately appear only after the first action.
  private func bind(_ planned: [PlannedAction], _ tree: UITree) -> [BoundAction]? {
    var out: [BoundAction] = []
    for (i, a) in planned.enumerated() {
      let wanted = s.data.map(a, s.data.reveal)
      guard Self.needsElement(a.kind) else { out.append(BoundAction(planned: a)); continue }
      let named = a.ref != nil || !(a.identifier ?? "").isEmpty || !(a.label ?? "").isEmpty
      if named, let e = ElementResolver.resolve(wanted, in: tree) {
        var p = a
        p.ref = e.ref; p.identifier = e.identifier; p.label = e.label
        out.append(BoundAction(planned: p, locator: locator(for: e, in: tree)))
      } else if let p = a.point {
        let rel = Point(x: p.x / max(tree.screenSize.x, 1), y: p.y / max(tree.screenSize.y, 1))
        out.append(BoundAction(planned: a, relativePoint: rel))
      } else if a.kind == .type, !named, i > 0 {
        out.append(BoundAction(planned: a))        // type into whatever the previous tap focused
      } else if i > 0, named {
        var p = a; p.ref = nil
        out.append(BoundAction(planned: p))
      } else { return nil }
    }
    return out
  }

  // MARK: Act

  /// `judgedAfter`: what must be true once this is done. A message the app shows on the way counts for it.
  private func perform(_ bound: [BoundAction], decidedOn tree: UITree, judgedAfter: Assertion? = nil) async throws {
    var tree = tree
    for (i, b) in bound.enumerated() {
      if i > 0 {
        tree = try await s.ofTheApp(try await s.snapshot())
        while try await clearedPopup(on: tree, judgedAfter.map(PopupStage.checking) ?? .acting) { tree = try await s.currentTree() }
      }
      var target: UIElement?
      if Self.needsElement(b.planned.kind) {
        if i == 0, let r = b.planned.ref { target = tree.element(ElementResolver.normalisedRef(r)) }
        if target == nil, let l = b.locator { target = ElementResolver.resolve(l, in: tokenised(tree)).flatMap { tree.element($0.ref) } }
        if target == nil, b.locator == nil {      // never a look-alike of something that was identified before
          var p = s.data.map(b.planned, s.data.reveal); p.ref = nil
          target = ElementResolver.resolve(p, in: tree)
        }
        // The action before may have opened a screen that takes a moment.
        if i > 0, target == nil, let l = b.locator {
          let end = Clock.monoMs() + s.timing.resolveWindowMs
          while target == nil, Clock.monoMs() < end {
            try await s.pause()
            tree = try await s.snapshot()
            target = ElementResolver.resolve(l, in: tokenised(tree)).flatMap { tree.element($0.ref) }
          }
        }
      }
      var shown = b.planned
      if let t = target { shown.ref = t.ref; shown.identifier = t.identifier; shown.label = t.label }
      if shown.point == nil, target == nil, let r = b.relativePoint {
        shown.point = Point(x: r.x * tree.screenSize.x, y: r.y * tree.screenSize.y)
      }
      actions.append(s.data.map(shown, s.data.mask))
      if target?.enabled == false { s.log("warn", "\(describe([shown])) is disabled") }

      if shown.kind == .launch {
        let already = s.launchIsFresh
        if !already { try await s.launch(reset: false) }
        outcomes.append(ActionOutcome(ok: true, channel: "launch", injectMs: s.launchMs))
        message = "the app was started \(already ? "just before this scenario" : "by this step") (\(Int(s.launchMs)) ms)"
        continue
      }
      if i == 0 { actedOn = ScreenSketch(tokenised(tree)) }
      let outcome = try await inject(shown, target: target, tree: &tree)
      s.launchIsFresh = false
      s.tree = nil
      outcomes.append(outcome)
      guard outcome.ok else {
        throw StepFailure(deviation: .actionFailed, message: "\(describe([shown])) failed: \(outcome.error ?? "no reason given") (\(outcome.channel))")
      }
      if shown.kind != .wait, let ms = await s.settle() {
        settleMs = (settleMs ?? 0) + ms
        if ms >= Double(s.timing.settleTimeoutMs) { s.log("warn", "the screen was still moving after \(s.timing.settleTimeoutMs) ms") }
      }
    }
  }

  private func inject(_ a: PlannedAction, target: UIElement?, tree: inout UITree) async throws -> ActionOutcome {
    func notFound() -> StepFailure { StepFailure(deviation: .elementNotFound, message: "\(describe([a])) is not on screen") }
    let action: DeviceAction
    switch a.kind {
    case .tap:
      if let t = target { action = .tapElement(ref: t.ref) } else if let p = a.point { action = .tapPoint(p) } else { throw notFound() }
    case .longPress, .swipeRow:
      guard let t = target else { throw notFound() }
      action = a.kind == .longPress ? .longPress(ref: t.ref) : .swipeRow(ref: t.ref, direction: a.text ?? "left")
    case .type:
      guard let text = a.text else { throw StepFailure(deviation: .actionFailed, message: "the step doesn't say what to type") }
      if target == nil, (a.identifier ?? a.label) != nil { throw notFound() }
      let value = s.data.reveal(text)
      if s.data.containsSecretValue(value) { s.typedSecret = true }
      action = .typeText(ref: target?.ref, text: value)
    case .clear:
      guard let t = target else { throw notFound() }
      action = .clearText(ref: t.ref)
    case .scroll: action = .scroll(direction: Self.direction(a) ?? "down")
    case .swipe: action = Self.swipe(Self.direction(a) ?? "left", on: target?.frame ?? Rect(x: 0, y: 0, width: tree.screenSize.x, height: tree.screenSize.y))
    case .pressKey: action = .pressKey(a.text ?? a.label ?? "return")
    case .wait: action = .wait(ms: Self.waitMs(a.text))
    case .launch: preconditionFailure("handled by the caller")
    }
    if case let .wait(ms) = action {
      try await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000)
      return ActionOutcome(ok: true, channel: "sleep", injectMs: Double(ms))
    }
    do {
      let o = try await s.device.perform(action, in: tree)
      if o.channel == ActionOutcome.touchedAfterPress { s.log("info", "the press changed nothing on the screen, so it was touched there") }
      // A tap that failed and visibly did nothing is safe to repeat once, on fresh element handles.
      guard !o.ok, case .tapElement = action, let t = target else { return o }
      let loc = ElementResolver.locator(for: t, in: tree), before = tree.signature()
      let fresh = try await s.snapshot()
      guard fresh.signature() == before, let again = ElementResolver.resolve(loc, in: fresh) else { return o }
      s.log("info", "tap failed (\(o.error ?? "no reason")); trying once more")
      tree = fresh
      return try await s.device.perform(.tapElement(ref: again.ref), in: fresh)
    } catch let f as StepFailure { throw f } catch {
      throw StepFailure.infrastructure("the device driver failed: \(error)")
    }
  }

  static func direction(_ a: PlannedAction) -> String? {
    let t = [a.text, a.label].compactMap { $0?.lowercased() }.joined(separator: " ")
    return ["down", "up", "left", "right"].first { t.contains($0) }
  }
  /// The finger moves the way the direction says: "swipe left" starts on the right.
  static func swipe(_ dir: String, on r: Rect) -> DeviceAction {
    let (dx, dy) = (r.width * 0.35, r.height * 0.25)
    let c = Point(x: r.midX, y: r.midY)
    let v: (Double, Double)
    switch dir { case "right": v = (dx, 0); case "up": v = (0, -dy); case "down": v = (0, dy); default: v = (-dx, 0) }
    return .swipe(from: Point(x: c.x - v.0, y: c.y - v.1), to: Point(x: c.x + v.0, y: c.y + v.1), durationMs: 250)
  }
  /// `PlannedAction.text` for a wait is milliseconds; a "s" suffix is accepted too. Capped at a minute.
  static func waitMs(_ t: String?) -> Int {
    let raw = (t ?? "").lowercased().trimmingCharacters(in: .whitespaces)
    let seconds = raw.hasSuffix("s") && !raw.hasSuffix("ms")
    guard let v = Double(raw.trimmingCharacters(in: CharacterSet(charactersIn: "ms "))), v.isFinite, v >= 0 else { return 1000 }
    return Int(min(seconds ? v * 1000 : v, 60_000))
  }

  // MARK: Check

  /// Re-reads the screen until the assertion holds or the window closes. Never healed, never re-interpreted.
  ///
  /// `approvals`: what a judge approved is remembered as the exact content of that screen. A replay that reaches the
  /// same content passes without a model; any difference, however small, goes back to the judge.
  private func check(_ assertion: Assertion, learnAs: Lane?, approvals: Bool, useMemory: Bool) async throws {
    let real = s.data.map(assertion, s.data.reveal)
    var awaitingApproved = approvals && useMemory && s.memory?.hasApprovals(key(MemoryKey.anyScreen)) == true
    let replaying = awaitingApproved
    var deadline = Clock.monoMs() + s.timing.assertWindowMs
    var judged: (signature: String, reason: String)?, judgeCalls = 0
    var tree = try await s.currentTree()
    while true {
      tree = try await s.ofTheApp(tree)
      while try await clearedPopup(on: tree, .checking(real)) {
        tree = try await s.currentTree()
        deadline = Clock.monoMs() + s.timing.assertWindowMs
      }
      let reason: String
      if var v = DeterministicCheck.run(real, tree) {
        // A tree with parts it can't describe may miss a text that is drawn on screen.
        if v.passed, let drawn = await drawnAnyway(real, tree) { v = Verdict(passed: false, reason: "\"\(drawn)\" is on screen (read from the screenshot)") }
        message = s.data.mask(v.reason)
        if v.passed {
          if let l = learnAs { remember(assertion, lane: l) }
          return
        }
        reason = v.reason
      } else if replaying, let e = s.memory?.approval(approvalKey(tree)) {
        note(.memory, "memory: same screen as when the judge approved it", .init(key: approvalKey(tree), entry: e, sameScreen: true))
        message = "the screen shows exactly what it showed when a judge approved this check"
        return
      } else if awaitingApproved, Clock.monoMs() < deadline {
        reason = ""        // the approved screen may still be on its way
      } else if let j = s.lanes.judge {
        if awaitingApproved {
          awaitingApproved = false
          deadline = Clock.monoMs() + s.timing.assertWindowMs
          let gone = s.memory?.approvedTexts(key(MemoryKey.anyScreen)).filter { t in !tokenised(tree).elements.contains { $0.label == t || $0.value == t } } ?? []
          resolvedBy = "judge: \(j.name) (the screen differs from the ones approved before\(gone.isEmpty ? "" : "; no longer shown: " + gone.map { "\"\($0)\"" }.joined(separator: ", ")))"
        }
        let sig = tree.contentDigest()
        if judged?.signature != sig, let missing = await unreadable(assertion, tree) {
          message = missing
          judged = (sig, missing)
        }
        if judged?.signature != sig, judgeCalls < 2 {
          let v = try await judge(j, assertion, tree)
          judgeCalls += 1
          lane = .judge; message = s.data.mask(v.reason)
          if v.passed {
            if approvals { await approve(assertion, judgedOn: tree, reason: v.reason) }
            return
          }
          judged = (sig, v.reason)
        }
        reason = judged?.reason ?? "the judge gave no answer"
      } else if Clock.monoMs() >= deadline {
        throw StepFailure.infrastructure("this assertion needs a judge model, and none is enabled under policy \(s.request.policy.rawValue)")
      } else { reason = "" }
      if Clock.monoMs() >= deadline {
        // What was expected did not show, so this stays a failed check. The pop-up may be why, so it is named.
        let popup = Popup(tree).flatMap { p -> String? in
          if p.isSystem { return p.isMeant(by: step) ? nil : p.inTheWay }
          if p.isMeant(by: step) { return p.keptAsEvidence }
          if case .tap = p.decision(s.interruptions, isCheck: true) { return p.keptAsEvidence }
          return p.inTheWay
        }
        throw StepFailure(deviation: .assertionFailed, message: popup.map { "\(reason). \($0)" } ?? reason)
      }
      try await s.pause()
      tree = try await s.snapshot()
    }
  }

  private func screenTexts(_ tree: UITree) async -> [OCRText] {
    guard s.permitsModelImage(tree), let shot = try? await s.device.screenshot(), !shot.png.isEmpty else { return [] }
    return (try? await OCR.read(shot)) ?? []
  }

  /// OCR before the judge: a quoted text that neither the elements nor the screenshot show fails the check at once.
  /// It can only fail a claim; what it finds proves nothing about role or place.
  private func unreadable(_ a: Assertion, _ tree: UITree) async -> String? {
    guard a.kind == .freeform, !ClaimEvidence.quoted(a.statement).isEmpty, !ClaimEvidence.isNegated(a.statement) else { return nil }
    let shown = tokenised(tree)
    // Secrets stay tokens here: a claim about one is left to the judge.
    guard s.data.secretTokens(in: a.statement).isEmpty else { return nil }
    return ClaimEvidence.missingText(a.statement, tree: shown, texts: await screenTexts(tree))
      .map { "\"\($0)\" is not on screen (neither in the elements nor on the screenshot)" }
  }

  /// The quoted text of a "should not see" check that the screenshot shows although the elements don't.
  private func drawnAnyway(_ a: Assertion, _ tree: UITree) async -> String? {
    let text: String?
    switch a.kind {
    case .notVisible: text = a.target ?? a.expected
    case .freeform: text = ClaimEvidence.isNegated(a.statement) ? ClaimEvidence.quoted(a.statement).first : nil
    default: text = nil
    }
    guard let text, !text.isEmpty, tree.hasUndescribedParts else { return nil }
    return OCRAnchors.shows(text, in: await screenTexts(tree)) ? s.data.mask(text) : nil
  }

  private func judge(_ j: AssertionJudge, _ a: Assertion, _ tree: UITree) async throws -> Verdict {
    try guardModelCall(j.name)
    let t0 = Clock.monoMs()
    do {
      let shot = s.permitsModelImage(tree) ? try? await s.device.screenshot() : nil
      let (v, usage) = try await j.judge(s.data.map(a, s.data.tokenise), tree: s.data.map(tree, s.data.tokenise), screenshot: shot)
      models.append(usage)
      return v
    } catch {
      models.append(ModelUsage(provider: j.name, lane: .judge, latencyMs: Clock.monoMs() - t0))
      throw StepFailure.infrastructure("the judge failed: \(j.name): \(error)")
    }
  }

  // MARK: Interruptions

  private enum PopupStage {
    case acting
    case undecided                 // not known yet whether the step is a check
    case checking(Assertion)
  }

  /// Closes a pop-up that this step is not about, if the playbook (or the list of harmless ones) says how. True if it did:
  /// the caller then reads the screen again and starts over. Throws when the pop-up must not be there.
  ///
  /// A message of the app is evidence. A check is made with the message on screen first, and the message is only closed if
  /// the check didn't depend on it, however the playbook names it. System prompts say nothing about the app.
  private func clearedPopup(on seen: UITree, _ stage: PopupStage) async throws -> Bool {
    var isCheck = step.effectiveKeyword == .then
    if case .checking = stage { isCheck = true }
    guard var popup = Popup(seen), !popup.isMeant(by: step) else { return false }
    switch popup.decision(s.interruptions, isCheck: isCheck) {
    case .leave: return false
    case .fail: break
    case .tap:
      guard !popup.isSystem else { break }
      switch stage {
      case .acting: break
      case .undecided: return false
      case let .checking(a): guard popup.mayClose(for: a, on: seen) else { return false }
      }
    }
    // The tree may be a moment old, and a pop-up that was just answered may still be fading out.
    try await s.pause()
    let tree = try await s.snapshot()
    guard let still = Popup(tree), still.text == popup.text else { return true }
    popup = still
    guard case let .tap(button, action, rule) = popup.decision(s.interruptions, isCheck: isCheck) else {
      throw StepFailure(deviation: .unexpectedScreen, message: popup.inTheWay)
    }
    guard interruptions.count < 3 else {
      throw StepFailure(deviation: .unexpectedScreen, message: "pop-ups keep coming; \(popup.inTheWay)")
    }
    interruptions.append(try await s.close(popup, button, action, rule: rule, on: tree))
    return true
  }

  // MARK: What changed

  /// Approved decisions for this step, the one whose screen looks most like this one first.
  private func approved(on tree: UITree) -> [MemoryEntry] {
    guard !readEveryTime, let m = s.memory else { return [] }
    let all = m.approved(key(MemoryKey.anyScreen)), now = ScreenSketch(tokenised(tree))
    let fit = all.map { $0.seen?.coverage(by: now) ?? 0 }
    return all.indices.sorted { (fit[$0], -$0) > (fit[$1], -$1) }.map { all[$0] }
  }
  private func replay(_ e: MemoryEntry) -> [BoundAction]? {
    e.actions.map { $0.map { a in
      BoundAction(planned: PlannedAction(kind: a.kind, identifier: a.locator?.identifier, label: a.locator?.label, text: a.text),
                  locator: a.locator, relativePoint: a.relativePoint)
    } }
  }
  private func bindRefs(_ b: [BoundAction], _ tree: UITree) -> [BoundAction] {
    guard var first = b.first, let l = first.locator else { return b }
    first.planned.ref = ElementResolver.resolve(l, in: tokenised(tree))?.ref
    return [first] + b.dropFirst()
  }

  /// Whether a fallback came to the approved decision, only on a screen that looks different.
  private func agrees(_ e: MemoryEntry, with bound: [BoundAction]) -> Bool {
    guard let a = e.actions, a.count == bound.count else { return false }
    return zip(a, bound).allSatisfy { old, new in
      guard old.kind == new.planned.kind, old.text == new.planned.text.map(s.data.tokenise) else { return false }
      if let l = old.locator {
        guard let n = new.locator else { return false }
        return l.identifier == n.identifier && l.label == n.label && l.role == n.role && (l.context == n.context || n.context == nil && n.isReplayable)
      }
      if let p = old.relativePoint { return new.locator == nil && new.relativePoint.map { abs($0.x - p.x) < 0.02 && abs($0.y - p.y) < 0.02 } == true }
      return new.locator == nil && new.relativePoint == nil
    }
  }

  private func isDisabledNow(_ e: MemoryEntry, _ bound: [BoundAction], _ tree: UITree) -> Bool {
    guard e.seen?.targetItem?.enabled == true, let l = bound.first?.locator, bound.first?.planned.kind == .tap else { return false }
    return ElementResolver.resolve(l, in: tokenised(tree))?.enabled == false
  }

  /// A replay that works still says whether the control has moved, and whether its screen has become another one.
  private func compare(_ hit: DecisionMemory.Hit, on tree: UITree) {
    let shown = tokenised(tree), e = hit.entry
    guard e.actions != nil else { return }
    let target = e.actions?.first?.locator.flatMap { ElementResolver.resolve($0, in: shown) }
    let now = ScreenSketch(shown, target: target?.ref), id = s.appMap?.screenId(for: shown)
    var other = false
    if let was = e.screenId, let id, was != id {
      other = true
      write(when: s.request.recordMemory) { try s.memory?.markStale(screenId: was, why: "the screen it was recorded on looks different now") }
    }
    // A keyboard that is open now and wasn't then lifts buttons over what they were below.
    if let target, e.seen?.showsKeyboard == now.showsKeyboard { change = ChangeClassifier.moved(e.seen, target, on: shown).map { masked($0.change) } }
    if e.seen == nil || e.screenId == nil || e.stale != nil || other || change != nil { s.seenNow[hit.key.id] = (now, id) }
  }

  /// Carries out a decision that differs from the approved one. The approved one stays; a person decides about this one.
  private func heal(_ bound: [BoundAction], _ lane: Lane, _ by: String, insteadOf old: MemoryEntry, among approved: [MemoryEntry],
                    _ f: ChangeClassifier.Finding, on tree: UITree) async throws {
    finding = f
    guard step.effectiveKeyword != .then else {
      throw StepFailure(deviation: .assertionFailed, message: "\(f.change.reason). A Then step is never carried out in another way than the approved one")
    }
    let d = draft(f, old, after: bound)
    if s.proposals?.get(id: d.id)?.state == .rejected {
      throw StepFailure(deviation: .elementNotFound, message: "\(f.change.reason). Doing \(describe(bound)) instead was rejected in review")
    }
    note(lane, by, nil)
    try await perform(bound, decidedOn: tree)
    change = masked(f.change); pendingReview = true
    draft = d
    let replaced = f.change.kind == .branch ? [] : approved.filter { $0.actions?.first?.locator == old.actions?.first?.locator }
    propose(d.id, bound, lane, replaces: replaced, on: tree)
    s.log("warn", "\"\(display)\" worked only in another way than the approved one (\(f.change.kind.rawValue): \(f.change.reason)); proposal \(d.id) waits for review")
  }

  private func propose(_ id: String, _ bound: [BoundAction], _ lane: Lane, replaces: [MemoryEntry], on tree: UITree) {
    guard s.request.recordMemory, let m = s.memory, let stored = storable(bound, on: tree) else { return }
    let shown = tokenised(tree), k = key(shown.signature())
    let entry = MemoryEntry(platform: k.platform, scenario: k.scenario, keyword: k.keyword, step: k.step, signature: k.signature, actions: stored, assertion: nil,
                            learnedFrom: lane, hits: 0, strikes: 0, order: (replaces.map(\.order).min() ?? 0), createdAt: Date(), lastHitAt: nil,
                            seen: ScreenSketch(shown, target: bound.first?.planned.ref), screenId: s.appMap?.screenId(for: shown))
    write { try m.propose(id, PendingDecision(replaces: replaces.map(entryId), entry: entry)) }
  }

  private func entryId(_ e: MemoryEntry) -> String { key(e.signature).id }

  private func draft(_ f: ChangeClassifier.Finding, _ old: MemoryEntry, after bound: [BoundAction]?) -> ProposalDraft {
    let before = replay(old).map(inFull) ?? "", after = bound.map(inFull)
    // The age of the approved entry is part of it: after memory was cleared or replaced it is a new question.
    let anchor = s.memory?.approved(key(MemoryKey.anyScreen)).min { $0.order < $1.order } ?? old
    let what = (bound ?? []).map { b in "\(b.planned.kind.rawValue)|\(b.locator?.role ?? "")|\(b.locator?.identifier ?? "")|\(b.locator?.label ?? "")" }.joined(separator: "\n")
    let id = "p-" + MemoryKey(playbookId: s.playbook.meta.id, platform: old.platform, scenario: old.scenario, keyword: old.keyword, step: old.step,
                              signature: "\(Int(anchor.createdAt.timeIntervalSince1970))\n\(bound == nil ? f.change.kind.rawValue : what)").id
    var edit: String?
    switch f.change.kind {
    case .renamed:
      // Only if the step spells out the old name. Ids are no words for a playbook reader, but that is what it says then.
      if let was = old.actions?.first?.locator, let e = f.element {
        for (a, b) in [(was.label, e.label), (was.identifier, e.identifier)] {
          if let a, let b, a != b, !b.isEmpty, step.text.contains("\"\(a)\"") { edit = "change this step to: \(step.text.replacingOccurrences(of: "\"\(a)\"", with: "\"\(b)\""))"; break }
        }
      }
    case .insertedStep:
      let label = f.element?.label ?? s.tree.flatMap { Popup($0) }?.buttons.first?.label
      edit = label.map { "add before this step: When I tap \"\($0)\"" } ?? "add a step before this one that gets past the new screen"
    case .removedStep: edit = "remove this step, or the steps up to the screen that comes now"
    case .preconditionMissing: edit = f.change.classifier == "rule: sign-in screen" || !f.change.classifier.hasPrefix("rule") ? "add to the front-matter: requires: [<what the sign-in playbook provides>]"
      : "add to the front-matter: requires: [<what the other playbook provides>]"
    default: break
    }
    return ProposalDraft(id: id, kind: f.change.kind, summary: s.data.mask(f.change.reason.prefix(1).uppercased() + f.change.reason.dropFirst()), before: before,
                         after: after, memoryKey: entryId(old), playbookEdit: edit.map { s.data.mask(s.data.displayText($0)) })
  }

  private func situation(_ old: MemoryEntry, _ tree: UITree) -> ChangeClassifier.Situation {
    let shown = tokenised(tree), id = s.appMap?.screenId(for: shown)
    let later = upcoming.flatMap { s.memory?.approved(Self.key(s, $0, scenario, MemoryKey.anyScreen)) ?? [] }
    return .init(old: old, now: shown, previous: s.lastActedOn, upcoming: later, screenId: id, providers: id.map(providers) ?? [])
  }

  /// Playbooks next to this one that provide something and have worked on this screen, when this one never has.
  private func providers(_ screenId: String) -> [String] {
    guard s.memory?.screenIds.contains(screenId) != true else { return [] }
    let folder = URL(fileURLWithPath: s.playbook.path).deletingLastPathComponent()
    let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasSuffix(".feature.md") }
    return files.sorted { $0.path < $1.path }.compactMap { f in
      guard let p = try? PlaybookParser.parse(fileAt: f), !p.meta.provides.isEmpty, p.meta.id != s.playbook.meta.id,
            DecisionMemory(root: URL(fileURLWithPath: s.request.memoryRoot), playbookId: p.meta.id).screenIds.contains(screenId) else { return nil }
      return p.meta.id
    }
  }

  /// Says what kind of change made the step fail. It never turns the failure into anything else.
  private func explain(_ f: StepFailure) async {
    pendingReview = false; draft = nil; change = nil
    guard f.status == .failed, f.deviation != .infrastructure, !Task.isCancelled else { return }
    if f.deviation == .appStopped {
      change = ChangeClassification(kind: .regression, confidence: 0.9, reason: "the app stopped running during the test", classifier: "rule: app stopped")
      return
    }
    // Nothing can be learned about the app from a screen that isn't its own.
    if f.deviation == .appNotInFront { return }
    if checking || step.effectiveKeyword == .then {
      if step.effectiveKeyword == .given, let t = try? await s.currentTree(), ChangeClassifier.asksToSignIn(t) {
        change = ChangeClassification(kind: .preconditionMissing, confidence: 0.8, reason: "the starting point is not given: the app asks to sign in", classifier: "rule: sign-in screen")
      } else if s.memory?.hasHeld(key(MemoryKey.anyScreen)) == true {
        change = ChangeClassification(kind: .regression, confidence: 0.9, reason: "this check has passed before and fails now", classifier: "rule: check held before")
      } else {
        change = ChangeClassification(kind: .unknown, confidence: 0.3, reason: "this check has never passed in a recorded run, so the expectation itself may be wrong", classifier: "rule: check never held")
      }
      return
    }
    guard let tree = try? await s.currentTree(), let old = approved(on: tree).first else { return }
    var found = finding ?? (f.deviation == .actionFailed ? .init(.unknown, 0.3, "none", "the control is there, but using it failed") : ChangeClassifier.missing(situation(old, tree)))
    if found.change.kind == .unknown, f.deviation != .actionFailed, let c = await askModel(tree) { found = c }
    finding = found
    change = masked(found.change)
    guard outcomes.isEmpty else { return }
    switch found.change.kind {
    case .renamed:
      // Nothing was tapped. Accepting the proposal is what makes the next run use the new name.
      guard let e = found.element, var bound = replay(old), bound.count == 1 else { return }
      bound[0].planned.ref = e.ref; bound[0].planned.identifier = e.identifier; bound[0].planned.label = e.label
      bound[0].locator = locator(for: e, in: tree)
      let d = draft(found, old, after: bound)
      draft = d
      propose(d.id, bound, .heuristic, replaces: approved(on: tree).filter { $0.actions?.first?.locator == old.actions?.first?.locator }, on: tree)
    case .insertedStep, .removedStep, .preconditionMissing: draft = draft(found, old, after: nil)
    default: break
    }
  }

  private func askModel(_ tree: UITree) async -> ChangeClassifier.Finding? {
    guard let j = s.lanes.explainer ?? s.lanes.judge, !s.request.expectZeroModelCalls else { return nil }
    for q in ChangeClassifier.questions {
      guard let v = try? await judge(j, Assertion(kind: .freeform, statement: q.claim), tree) else { return nil }
      guard v.passed else { continue }
      var f = ChangeClassifier.Finding(q.kind, 0.5, "", v.reason.isEmpty ? q.claim : v.reason)
      f.change.classifier = j.name
      return f
    }
    return nil
  }

  private func masked(_ c: ChangeClassification) -> ChangeClassification { var c = c; c.reason = s.data.mask(c.reason); return c }

  // MARK: Memory

  /// The actions as memory keeps them, or nil if they can't be replayed safely.
  private func storable(_ bound: [BoundAction], on tree: UITree) -> [StoredAction]? {
    let stored = bound.map { b in
      // Keep the text as a token so the value itself never reaches the disk.
      StoredAction(kind: b.planned.kind, locator: b.locator, relativePoint: b.locator == nil ? b.relativePoint : nil,
                   screen: b.locator == nil && b.relativePoint != nil ? tokenised(tree).contentDigest() : nil,
                   text: b.planned.text.map(s.data.tokenise))
    }
    // A point is only checked against the screen before the first action, so a later one can't be replayed.
    let replayable = stored.enumerated().allSatisfy { i, a in
      if let l = a.locator { return l.isReplayable }
      return a.relativePoint != nil ? i == 0 : !Self.needsElement(a.kind) || a.kind == .type
    }
    let leaks = stored.contains { s.data.containsSecretValue($0.locator?.label) || s.data.containsSecretValue($0.locator?.identifier) }
    return replayable && !leaks ? stored : nil
  }
  /// `I tap "X" next to "Y"` is read from the words on the screen at hand, every time: a locator cannot say which row is
  /// meant, so nothing is remembered, replayed, healed or left to a model for it. Y gone means not found.
  /// The same for a long press or a swipe on a row, which a model or a healed locator would turn into something else.
  private var readEveryTime: Bool { HeuristicDecider.beside(step.text) != nil || HeuristicDecider.isGesture(step.text) }

  private func remember(_ bound: [BoundAction], lane: Lane, on tree: UITree) {
    guard !readEveryTime, s.request.recordMemory, let m = s.memory, let stored = storable(bound, on: tree) else { return }
    write {
      let shown = tokenised(tree), k = key(shown.signature())
      // An entry that was there before and is only confirmed stays, also if the scenario fails later.
      let known = !m.approved(k).isEmpty
      let target = bound.first?.locator.flatMap { ElementResolver.resolve($0, in: shown) }
      try m.record(k, actions: stored, lane: lane, seen: ScreenSketch(shown, target: target?.ref), screenId: s.appMap?.screenId(for: shown))
      if isModel(lane), !known { s.learnedKeys.append(k) }
    }
  }
  private func remember(_ a: Assertion, lane: Lane) {
    guard s.request.recordMemory, let m = s.memory, a.kind != .freeform else { return }
    write { let k = key(MemoryKey.anyScreen); try m.record(k, assertion: s.data.map(a, s.data.tokenise), lane: lane); s.learnedKeys.append(k) }
  }
  private func approvalKey(_ tree: UITree) -> MemoryKey {
    key(MemoryKey.approvedPrefix + tokenised(tree).claimDigest())
  }
  /// Turns a judge's yes into a check that needs no model. Kept only if the screen held still while the judge was
  /// looking (so the screen it saw is the screen that gets stored) and the tree can express what was claimed.
  private func approve(_ a: Assertion, judgedOn tree: UITree, reason: String) async {
    guard s.request.recordMemory, let m = s.memory, !StepLanguage.dependsOnLooks(step.text), !tree.hasUndescribedParts else { return }
    guard let now = try? await s.snapshot(), now.claimDigest() == tree.claimDigest() else {
      s.log("info", "the screen changed while \"\(display)\" was being judged, so the next run will judge it again"); return
    }
    let about = a.statement + " " + reason
    let texts = tokenised(tree).elements.compactMap { $0.label ?? $0.value }.filter { !$0.isEmpty && TargetWords.share(about, $0) }
    write {
      let k = approvalKey(tree)
      try m.record(k, assertion: s.data.map(a, s.data.tokenise), lane: .judge, reliedOn: Array(texts.prefix(5)))
      s.learnedKeys.append(k)
    }
  }
  private func write(when wanted: Bool = true, _ f: () throws -> Void) {
    guard wanted else { return }
    do { try f() } catch { s.log("warn", "could not write decision memory: \(error)") }
  }

  // MARK: Wording

  private func describe(_ b: [BoundAction]) -> String { describe(b.map(\.planned)) }
  /// With label and id, for a reviewer: often only one of them has changed.
  private func inFull(_ b: [BoundAction]) -> String {
    b.map { a in
      guard let label = a.planned.label, !label.isEmpty, let id = a.planned.identifier, !id.isEmpty else { return describe([a]) }
      return s.data.mask("\(a.planned.kind.rawValue) \"\(label)\" (id=\(id))")
    }.joined(separator: ", ")
  }
  private func describe(_ a: [PlannedAction]) -> String {
    s.data.mask(a.map { p in
      var t = p.kind.rawValue
      if let i = p.identifier, !i.isEmpty { t += " id=\(i)" }
      else if let l = p.label, !l.isEmpty { t += " \"\(l)\"" }
      else if let pt = p.point { t += " (\(Int(pt.x)), \(Int(pt.y)))" }
      else if let r = p.ref { t += " @\(ElementResolver.normalisedRef(r))" }
      return t
    }.joined(separator: ", "))
  }
}
