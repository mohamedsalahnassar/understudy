// An app held open for a coding agent that explores it. The agent acts in playbook steps only, and they go through the
// same executor, rules and device driver as a finished test: what worked here is a step a test can hold.
import Foundation
import GovernanceKit
import ModelKit
import PlaybookKit
import UnderstudyCore

public actor LiveSession {
  /// One step that worked since the last clean start, and the screen after it.
  public struct Walked: Sendable {
    public var text: String
    public var isCheck: Bool
    public var tree: UITree
    /// File name in the session's `screens/`.
    public var picture: String?
  }
  public struct Screen: Sendable {
    public var text: String
    public var picture: String?
    /// Small JPEG for the agent, when it asked for one.
    public var image: Data?
  }
  public struct Outcome: Sendable {
    public var lines: [String]
    public var allWorked: Bool
    public var screen: Screen
  }
  public struct Replay: Sendable {
    public var passed: Bool
    public var message: String
    /// Why its final check would pass although the case went wrong; empty when at least one check is strong.
    public var weak: [String]
    public var runDir: URL
    public var finalPicture: URL?
  }

  public nonisolated let appId: String
  public nonisolated let info: DeviceInfo
  public nonisolated let answers: DiscoveryAnswers?
  /// Letters for made-up names, so that what this session makes can be told from what was there.
  public nonisolated let token: String

  private let device: GuardedDriver
  private let project: URL
  private let folder: URL
  private let secrets: SecretResolver
  private let timing: EngineTiming
  private let pace: Pace
  private let state: RunState
  private let mask: ScreenMask
  private let data: [String: String]
  private let allowed: Set<PermissionKind>
  private var pictures = 0
  private var walked: [Walked] = []
  private var clean: UITree?
  private var prompts: [(title: String, allowed: Bool)] = []
  /// Why what was walked can't become a case any more.
  private var broken: String? = "the app has not been started from clean"
  private var typedSecret = false
  private var busy = false
  private var queue: [CheckedContinuation<Void, Never>] = []

  /// Screens go to whatever model the agent runs on, so an organisation's policy has to allow a frontier model.
  public static func requireAllowed() throws {
    guard try PolicyContext.cap(.frontier).policy == .frontier else {
      throw UnderstudyError("org-policy", "the organisation's policy does not let screens leave this Mac, and an agent that explores sends them to its model")
    }
  }

  /// `folder`: where pictures and the logs of this session go.
  public init(app: String, platform: Platform, deviceId: String?, project: URL, folder: URL, provider: DeviceProvider? = nil,
              secrets: SecretResolver = SecretResolver(), timing: EngineTiming = EngineTiming(), pace: Pace = Pace(), token: String? = nil) async throws {
    try Self.requireAllowed()
    let answers = try DiscoveryFile.find(from: project).flatMap { try DiscoveryFile.load($0) }
    if answers?.modelPolicy == "local" || answers?.modelPolicy == "offline" {
      throw UnderstudyError("policy", "\(DiscoveryFile.relativePath) says modelPolicy: \(answers!.modelPolicy!), so screens must not leave this Mac. An exploring agent sends them to its model: a person has to change that answer first")
    }
    let devices = try provider ?? Factory.deviceProvider(for: platform)
    var id = deviceId
    if id == nil { id = try await devices.listDevices().first { $0.platform == platform && $0.state.lowercased() == "booted" }?.id }
    guard let id else { throw UnderstudyError("no-device", "no booted \(platform.rawValue) device; start one, or name it") }
    let base = try await devices.driver(for: id)

    // What must not be entered is treated like what must not be tapped.
    var rules = try GuardRules.load(playbook: project)
    rules += (answers?.outOfScope ?? []).map { ForbiddenRule(pattern: $0, reason: "out of scope (question 13)", source: "questionnaire 13") }
    let device = GuardedDriver(base, rules: rules, discovering: true, scrolling: true, confirm: GuardConfirm.decline)
    try FileManager.default.createDirectory(at: folder.appendingPathComponent("screens"), withIntermediateDirectories: true)
    device.attachLog(folder.appendingPathComponent("guard.jsonl"))

    var data: [String: String] = [:]
    if let a = answers?.accounts?.first {
      if let u = a.username { data["username"] = u }
      if let s = a.secret { data["password"] = s }
    }
    let template = try TemplateData(meta: data, overrides: [:], usedIn: data.keys.map(TemplateData.token), resolver: secrets)
    let work = project.appendingPathComponent(Brand.workDirName)
    let request = RunRequest(playbookPath: folder.path, deviceId: id, platform: platform, policy: .offline, useMemory: false, recordMemory: false,
                             outputRoot: work.appendingPathComponent("runs").path, memoryRoot: work.appendingPathComponent("memory").path,
                             expectZeroModelCalls: true, captureEvidence: false)
    let book = Playbook(path: folder.path, meta: PlaybookMeta(id: "live", app: [platform.rawValue: app], platforms: [platform], data: data), featureName: "live", scenarios: [])
    let log = SessionLog(folder.appendingPathComponent("session.jsonl"))
    state = RunState(device: device, lanes: Lanes(heuristic: HeuristicDecider()), memory: nil, request: request, playbook: book, data: template,
                     timing: timing, appId: app, log: { log.write($0, template.mask($1)) })
    self.log = log
    self.appId = app; self.info = base.info; self.answers = answers; self.device = device; self.project = project; self.folder = folder
    self.secrets = secrets; self.timing = timing; self.pace = pace; self.data = data
    self.token = token ?? String((0..<4).map { _ in "bcdfghjkmnpqrstvwz".randomElement()! })
    mask = ScreenMask(secrets: Self.typedSecrets(answers, secrets))
    allowed = Set((answers?.allowedPermissions ?? []).compactMap(PermissionKind.init))
  }
  private let log: SessionLog

  /// The values that must never reach a model: the accounts' secrets and user names given as secrets.
  static func typedSecrets(_ answers: DiscoveryAnswers?, _ resolver: SecretResolver) -> [String] {
    (answers?.accounts ?? []).flatMap { [$0.secret, $0.username] }.compactMap { $0 }
      .filter { $0.hasPrefix(SecretResolver.urlScheme) }.compactMap { try? resolver.resolve(reference: $0) }
  }

  // MARK: What the agent does

  /// The app's data wiped and the app opened: every case starts here.
  public func start(picture: Bool) async throws -> Screen {
    await take(); defer { free() }
    walked = []; prompts = []; typedSecret = false; clean = nil; broken = nil
    do { try await state.launch(reset: true) } catch let f as StepFailure { throw UnderstudyError("launch", f.message) }
    let (tree, notes) = try await arrive(after: "the clean start")
    clean = tree
    log.write("start", "clean start")
    return try await screen(tree, notes, picture)
  }

  public func look(picture: Bool) async throws -> Screen {
    await take(); defer { free() }
    let (tree, notes) = try await arrive(after: "waiting")
    return try await screen(tree, notes, picture)
  }

  /// Does the steps in order and stops at the first that does not work.
  public func perform(_ steps: [String], picture: Bool) async throws -> Outcome {
    await take(); defer { free() }
    var lines: [String] = [], notes: [String] = [], ok = true
    var tree = try await state.currentTree()
    for (i, raw) in steps.enumerated() {
      let text = Self.bare(raw)
      do {
        let said = try await one(text)
        let (now, more) = try await arrive(after: text)
        // Said, not failed: some taps show nothing. But a step without effect should not go into a case unnoticed.
        let idle = more.isEmpty && said == nil && HeuristicDecider.isTouch(text) && now.compactText(maxElements: .max) == tree.compactText(maxElements: .max)
        tree = now; notes += more
        let shot = (try? await save(now))?.name
        walked.append(Walked(text: text, isCheck: Self.isCheck(text), tree: state.data.map(now, state.data.mask), picture: shot))
        lines.append("\(i + 1) ok: \(text)" + (said.map { " (\($0))" } ?? "") + (idle ? " (no name on the screen changed)" : ""))
        log.write("step", "ok: \(state.data.mask(text))")
        if broken != nil { ok = false; lines.append("stopped: \(broken!)"); break }
      } catch {
        let why = Self.advice((error as? StepFailure)?.message ?? "\(error)", text, state.tree ?? tree)
        lines.append("\(i + 1) FAILED: \(text): \(state.data.mask(why))")
        log.write("step", "failed: \(state.data.mask(text)): \(state.data.mask(why))")
        ok = false
        let (now, more) = try await arrive(after: text)
        tree = now; notes += more
        break
      }
    }
    if !ok, lines.count < steps.count { lines.append("the other \(steps.count - lines.count) were not tried") }
    return Outcome(lines: lines, allWorked: ok, screen: try await screen(tree, notes, picture))
  }

  /// The steps since the clean start, for a case; throws when they don't hang together.
  public func path() async throws -> (steps: [Walked], weak: [String], interruptions: String) {
    await take(); defer { free() }
    if let broken { throw UnderstudyError("case", "what was done since the last clean start can't be a case: \(broken). Start clean and walk the case again") }
    guard !walked.isEmpty else { throw UnderstudyError("case", "nothing has been done since the clean start") }
    return (walked, CheckStrength.doubts(walked.map { ($0.text, $0.tree) }, clean: clean), PermissionNotes.entries(prompts))
  }
  public nonisolated var account: (hasName: Bool, hasPassword: Bool) { (answers?.accounts?.first?.username != nil, answers?.accounts?.first?.secret != nil) }
  public func accountData(usedIn steps: [String]) -> [String: String] {
    let used = Set(steps.flatMap(TemplateData.placeholders(in:)))
    return data.filter { used.contains($0.key) }
  }

  /// Runs a written playbook from a clean start, by the ordinary runner, with no model.
  public func replay(_ playbook: URL) async throws -> Replay {
    await take(); defer { free() }
    broken = "a playbook was replayed after it"
    let p = try RunSession.loadPlaybook(playbook.path)
    var request = state.request
    request.playbookPath = playbook.path; request.recordMemory = true; request.captureEvidence = true
    let memory = DecisionMemory(root: URL(fileURLWithPath: request.memoryRoot), playbookId: p.meta.id)
    let runner = Runner(device: device, lanes: Lanes(heuristic: HeuristicDecider()), memory: memory, sink: nil, secrets: secrets, timing: timing)
    let r = try await runner.run(p, request: request)
    device.attachLog(folder.appendingPathComponent("guard.jsonl"))
    state.tree = nil; state.launchIsFresh = false
    let runDir = URL(fileURLWithPath: request.outputRoot).appendingPathComponent(r.runId)
    let steps = r.scenarios.flatMap(\.steps)
    let bad = steps.first { $0.status == .failed || $0.status == .error }
    let passed = r.status == .passed && r.modelCalls == 0
    let message = passed ? "passed from a clean start, \(steps.count) steps, no model"
      : bad.map { "step \($0.index) \"\($0.text)\" \($0.status.rawValue): \($0.message ?? $0.deviation.rawValue)" } ?? "\(r.status.rawValue): \(r.warnings?.first ?? "no reason given")"
    var weak: [String] = []
    if passed {
      let seen = steps.compactMap { s -> (String, UITree)? in
        guard let path = s.treePath, let d = try? Data(contentsOf: runDir.appendingPathComponent(path)), let t = try? EngineJSON.decoder().decode(UITree.self, from: d) else { return nil }
        return (s.text, t)
      }
      weak = seen.count == steps.count ? CheckStrength.doubts(seen, clean: clean) : ["the screens of the replay could not be read, so its checks were not judged"]
    }
    log.write("replay", "\(playbook.lastPathComponent): \(message)")
    return Replay(passed: passed, message: message, weak: weak, runDir: runDir,
                  finalPicture: steps.last(where: { $0.screenshotPath != nil })?.screenshotPath.map { runDir.appendingPathComponent($0) })
  }

  // MARK: Inside

  /// One request at a time, in the order they came: an agent may send the next before it has the answer to the last.
  private func take() async {
    if !busy { busy = true; return }
    await withCheckedContinuation { queue.append($0) }
  }
  private func free() { if queue.isEmpty { busy = false } else { queue.removeFirst().resume() } }

  private func one(_ text: String) async throws -> String? {
    guard HeuristicDecider.reads(text) else {
      throw UnderstudyError("step", "not a wording that runs without a model. Use the forms of the phrasebook, such as I tap \"X\", I enter \"v\" into the \"F\" field, I should see \"X\"")
    }
    let unknown = TemplateData.placeholders(in: text).filter { data[$0] == nil }
    guard unknown.isEmpty else { throw UnderstudyError("step", "no value for \(unknown.map(TemplateData.token).joined(separator: ", ")): no such account detail is configured") }
    let keyword: StepKeyword = Self.isCheck(text) ? .then : .when
    let step = PlaybookStep(keyword: keyword, effectiveKeyword: keyword, text: text, line: 1)
    if data["password"] != nil, text.contains(TemplateData.token("password")) { typedSecret = true }
    let exec = StepExecutor(state: state, step: state.data.engineStep(step), display: state.data.displayText(text), scenario: "live", history: [])
    try await exec.run()
    prompts += exec.interruptions.map { ($0.title, $0.action == "accept") }
    return exec.interruptions.isEmpty ? nil : "closed " + exec.interruptions.map { "\"\($0.title)\" with \"\($0.button)\"" }.joined(separator: ", ")
  }

  /// The app's own screen: permission prompts answered by the questionnaire, another app in front noticed.
  private func arrive(after label: String) async throws -> (UITree, [String]) {
    let front = FrontApp(device: device, appId: appId, pace: pace, progress: { [log, mask] in log.write("prompt", mask.text($0)) }, allowed: allowed, tap: { [device] e, seen, _ in
      _ = try await device.perform(.tapElement(ref: e.ref), in: seen)
    })
    var notes: [String] = []
    let first: UITree
    do { first = try await state.snapshot() } catch let f as StepFailure { throw UnderstudyError("device", f.message) }
    let answered = try await front.decline(first)
    let after = try await front.look(after: "\"\(label)\"", answered)
    let looked: FrontApp.Looked
    switch after { case .app(let l), .away(_, let l), .blind(_, let l): looked = l }
    for p in looked.prompts {
      prompts.append((p.title, p.allowed))
      notes.append("A permission prompt was \(p.allowed ? "allowed" : "refused"), as the project's answers say: \(p.text)")
    }
    if let u = looked.unanswered { broken = "a permission prompt has no button that clearly refuses it"; notes.append("Left open, no button clearly refuses it: \(u)") }
    if case .blind(let why, _) = after { notes.append(why) }
    if case .away(let what, _) = after {
      broken = what
      notes.append("\(what). The app was opened again; its data is kept.")
      do { try await state.launch(reset: false) } catch let f as StepFailure { throw UnderstudyError("launch", f.message) }
      return (try await state.currentTree(), notes)
    }
    state.tree = looked.tree; state.treeAt = Clock.monoMs()
    return (looked.tree, notes)
  }

  private func save(_ tree: UITree) async throws -> (name: String, png: Data)? {
    let shot = try await device.screenshot()
    // After a password was typed, no field is shown any more: a field can show what it holds.
    let typed = typedSecret ? Set(tree.elements.filter { InputFields.fieldRoles.contains($0.role) }.map(ElementKey.init)) : []
    guard let png = mask.picture(shot, tree: FieldNames.naming(tree), typed: typed) else { return nil }
    pictures += 1
    let name = String(format: "%04d.png", pictures)
    try png.write(to: folder.appendingPathComponent("screens").appendingPathComponent(name))
    return (name, png)
  }

  private func screen(_ tree: UITree, _ notes: [String], _ picture: Bool) async throws -> Screen {
    let saved = picture ? try await save(tree) : nil
    let text = (notes + [Self.describe(tree)]).joined(separator: "\n")
    return Screen(text: mask.text(state.data.mask(text)), picture: saved?.name, image: saved.flatMap { SmallPicture.jpeg($0.png, width: 460) })
  }

  /// The controls and texts by the names a step uses.
  static func describe(_ tree: UITree) -> String {
    // A container's identifier alone is nothing to act on or to check.
    let named = ScreenNames.controls(tree).filter { $0.role != "other" || !($0.label ?? "").isEmpty }
    var lines = ScreenNames.list(named) { ScreenNames.neighbour(of: $0, in: tree, now: Date(), mask: ScreenMask(secrets: [])) }
    let refs = Set(named.map(\.ref)), size = tree.screenSize
    let nameless = tree.elements.filter { !refs.contains($0.ref) && ElementResolver.hittableRoles.contains($0.role) && ($0.label ?? "").isEmpty && ($0.identifier ?? "").isEmpty
      && $0.children.isEmpty && $0.frame.width >= 12 && $0.frame.height >= 12 }
    if !nameless.isEmpty, size.x > 0, size.y > 0 {
      lines.append("without a name, so no step can reach them: " + nameless.prefix(8).map {
        "\($0.role) at \(Int($0.frame.midX / size.x * 100))% from the left, \(Int($0.frame.midY / size.y * 100))% from the top" }.joined(separator: "; "))
    }
    return "<screen>\n" + (lines.isEmpty ? "(nothing here has a name)" : lines.joined(separator: "\n")) + "\n</screen>"
  }

  public static func plain(_ s: String) -> String { bare(s) }
  public static func isStepCheck(_ s: String) -> Bool { isCheck(bare(s)) }
  /// Whether a step runs without a model.
  public static func isReadable(_ s: String) -> Bool { HeuristicDecider.reads(s) }

  /// The runner speaks of models here; an agent is helped more by the names it could have used.
  static func advice(_ why: String, _ step: String, _ tree: UITree) -> String {
    let short = why.replacingOccurrences(of: #" \(no model lane is enabled[^)]*\)"#, with: "", options: .regularExpression)
    let quoted = step.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
    guard short.contains("no single element"), let name = quoted.first(where: { short.contains("\"\($0)\"") }) else { return short }
    let same = FieldNames.naming(tree).elements.filter { e in [e.label, e.identifier].contains { $0.map { CheckStrength.says($0, name) } == true } }
    if same.isEmpty { return short + ". Nothing on the screen has that name" }
    let ids = same.compactMap { e in e.identifier.map { "\(e.role) id \"\($0)\"" + (e.label.map { " (\"\($0)\")" } ?? "") } }
    return short + ". \(same.count) thing\(same.count == 1 ? "" : "s") on the screen \(same.count == 1 ? "has" : "have") that in the name"
      + (ids.isEmpty ? ", without identifiers: use next to" : ": use the identifier, " + ids.prefix(6).joined(separator: ", "))
  }

  static func bare(_ s: String) -> String {
    s.trimmingCharacters(in: .whitespacesAndNewlines)
      .replacingOccurrences(of: #"^(?:[*\-]\s+)?(?:(?:Given|When|Then|And|But)\s+)?"#, with: "", options: .regularExpression)
  }
  static func isCheck(_ s: String) -> Bool { s.range(of: #"\bshould\b|\bshouldn't\b|^I (?:do not |don't )?see "#, options: [.regularExpression, .caseInsensitive]) != nil }
}

/// What happened, one JSON object a line.
final class SessionLog: @unchecked Sendable {
  private let lock = NSLock(), url: URL
  init(_ url: URL) { self.url = url }
  func write(_ kind: String, _ message: String) {
    guard var d = try? JSONSerialization.data(withJSONObject: ["at": ISO8601DateFormatter().string(from: Date()), "kind": kind, "message": message], options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
    d.append(0x0A)
    lock.withLock {
      if let h = try? FileHandle(forWritingTo: url) { defer { try? h.close() }; h.seekToEndOfFile(); h.write(d) } else { try? d.write(to: url) }
    }
  }
}
