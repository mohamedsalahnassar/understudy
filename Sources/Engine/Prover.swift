// `understudy prove`: is this test worth trusting? It has to pass from a clean start more than once without a model, and it has to FAIL
// when its last action is left out. A test that passes although nothing was done proves nothing, whoever wrote it.
import CryptoKit
import Foundation
import ModelKit
import PlaybookKit
import UnderstudyCore

public struct ScenarioProof: Codable, Equatable, Sendable {
  public enum CanFail: String, Codable, Sendable { case yes, no, unknown }
  public var name: String
  public var passes: Int, runs: Int
  /// Whether it failed when `omitted` was left out.
  public var canFail: CanFail
  public var omitted: String?
  /// What noticed that, or why nobody knows.
  public var detail: String
  public var problems: [String]
  /// Steps in free wording: they replay from what a model once decided.
  public var learned: [String]
  /// Each check on its own. Doesn't change the verdict: a check of the starting point is meant to be true before anything is done.
  public var checks: [CheckProof]?
  public var proven: Bool { runs > 0 && passes == runs && canFail == .yes }
}

public struct Proof: Codable, Sendable {
  public var playbook: String, id: String, platform: Platform, device: String, at: Date
  /// Of the file's bytes: a playbook that changed since is no longer proven.
  public var sha256: String
  public var scenarios: [ScenarioProof]
  public var runDirs: [String]
  public var modelCalls: Int
  /// A run that could not be judged: the device, not the test.
  public var error: String?
  public var proven: Bool { error == nil && !scenarios.isEmpty && scenarios.allSatisfy(\.proven) }
}

public enum Prover {
  static let omittedNote = "left out on purpose, to see whether the checks notice"

  static func isCheck(_ text: String) -> Bool {
    if ControlStep.parse(text) != nil { return false }
    return LiveSession.isCheck(text) || StepAnnotations.check(in: text) != nil || StepAnnotations.capture(in: text) != nil || !StepWording.instructs(text) && !isLaunch(text)
  }
  static func isLaunch(_ text: String) -> Bool { text.range(of: #"^(?:the app(?:lication)? is launched|I (?:launch|open)(?: the)? app(?:lication)?)\.?$"#, options: [.regularExpression, .caseInsensitive]) != nil }

  /// The last thing done before the last checks; nil when there is none to leave out.
  static func lastAction(_ steps: [PlaybookStep]) -> Int? {
    guard let i = steps.lastIndex(where: { !isCheck($0.text) && !isLaunch($0.text) }), i + 1 < steps.count else { return nil }
    return i
  }

  /// `times` clean replays, then one with each scenario's last action left out. Nothing is learned and nothing is recorded.
  public static func prove(_ base: RunRequest, times: Int, proofRoot: URL, run: (RunRequest, String) async throws -> RunResult) async throws -> Proof {
    let playbook = try RunSession.loadPlaybook(base.playbookPath, strict: true)
    var request = base
    request.policy = .offline; request.recordMemory = false; request.captureEvidence = true; request.outputRoot = proofRoot.path
    let platform = request.platform ?? RunSession.platform(of: playbook)
    var proof = Proof(playbook: base.playbookPath, id: playbook.meta.id, platform: platform, device: "", at: Date(), sha256: hash(base.playbookPath) ?? "",
                      scenarios: [], runDirs: [], modelCalls: 0)
    var results: [RunResult] = []
    for i in 1...max(1, times) {
      let r = try await run(request, "replay \(i) of \(max(1, times))")
      results.append(r); proof.runDirs.append(proofRoot.appendingPathComponent(r.runId).path); proof.modelCalls += r.modelCalls
      if r.status != .passed { break }       // it already isn't proven, and the reason is in this run
    }
    proof.device = results[0].device.name
    if let bad = results.last, bad.status == .error || bad.status == .skipped {
      proof.error = bad.blocked?.message ?? bad.scenarios.flatMap(\.steps).first { $0.status == .error }?.message ?? "the run could not be judged"
    }
    var without: RunResult?
    if proof.error == nil, results.allSatisfy({ $0.status == .passed }) {
      request.omitLastAction = true
      without = try await run(request, "once more without the last action")
      proof.runDirs.append(proofRoot.appendingPathComponent(without!.runId).path)
    }
    let chosen = Runner.select(playbook.scenarios, request, playbookTags: playbook.meta.tags)
    for (n, s) in chosen.enumerated() {
      let mine = results.compactMap { $0.scenarios.indices.contains(n) ? $0.scenarios[n] : nil }
      var p = ScenarioProof(name: results[0].scenarios.indices.contains(n) ? results[0].scenarios[n].name : s.name,
                            passes: mine.filter { $0.status == .passed }.count, runs: mine.count, canFail: .unknown, detail: "", problems: [], learned: [])
      p.learned = s.steps.map(\.text).filter { !HeuristicDecider.reads($0) && StepAnnotations.check(in: $0) == nil && StepAnnotations.capture(in: $0) == nil }
      judge(&p, s, mine.last, without.flatMap { $0.scenarios.indices.contains(n) ? $0.scenarios[n] : nil })
      if let m = mine.last, m.status == .passed, let r = results.last {
        let seen = screens(m, runDir: proofRoot.appendingPathComponent(r.runId))
        p.problems += doubts(m, s, seen)
        let noticed = p.canFail == .yes ? without?.scenarios[n].steps.firstIndex { $0.status == .failed } : nil
        p.checks = CheckProofs.of(m.steps.map { ($0.text, $0.line) }, after: seen, noticed: noticed)
      }
      proof.scenarios.append(p)
    }
    return proof
  }

  static func judge(_ p: inout ScenarioProof, _ s: PlaybookScenario, _ normal: ScenarioResult?, _ without: ScenarioResult?) {
    guard let i = lastAction(s.steps) else { p.canFail = .no; p.detail = "there is no action with a check after it"; return }
    p.omitted = normal?.steps.indices.contains(i) == true ? normal!.steps[i].text : s.steps[i].text
    if let bad = normal?.steps.first(where: { $0.status == .failed || $0.status == .error }) {
      p.detail = "not tried, because the test does not pass: step \(bad.index), \(bad.text): \(bad.message ?? bad.status.rawValue)"; return
    }
    guard let w = without else { p.detail = "not tried, because another scenario does not pass"; return }
    switch w.steps.firstIndex(where: { $0.status == .failed || $0.status == .error }) {
    case nil where w.status == .passed:
      p.canFail = .no; p.detail = "it passes even when \"\(p.omitted!)\" is left out, so its checks don't notice whether that worked"
    // Only a check that found something else counts. A pop-up in the way or a stopped app would have stopped any test.
    case let f? where f > i && w.steps[f].status == .failed && w.steps[f].deviation == .assertionFailed: p.canFail = .yes; p.detail = "without \"\(p.omitted!)\" it fails at: \(w.steps[f].text)"
    case let f?: p.detail = "without the last action it stopped at another place, \"\(w.steps[f].text)\": \(w.steps[f].message ?? w.steps[f].status.rawValue)"
    default: p.detail = "the run without the last action could not be judged"
    }
  }

  /// The screen each step ended on; nil where none was kept.
  private static func screens(_ r: ScenarioResult, runDir: URL) -> [UITree?] {
    r.steps.map { s in s.treePath.flatMap { try? Data(contentsOf: runDir.appendingPathComponent($0)) }.flatMap { try? EngineJSON.decoder().decode(UITree.self, from: $0) } }
  }

  /// The same judgement the explorer makes, from the screens of a passing run. A typed check asks something else than the screen.
  private static func doubts(_ r: ScenarioResult, _ s: PlaybookScenario, _ screens: [UITree?]) -> [String] {
    guard let i = lastAction(s.steps), !s.steps[(i + 1)...].contains(where: { StepAnnotations.check(in: $0.text) != nil }) else { return [] }
    let seen = zip(r.steps, screens).compactMap { step, t in t.map { (step.text, $0) } }
    guard seen.count == r.steps.count, let first = r.steps.first else { return [] }
    return CheckStrength.doubts(seen, clean: isLaunch(first.text) ? seen[0].1 : nil)
  }

  // MARK: Kept proofs

  static func hash(_ path: String) -> String? {
    (try? Data(contentsOf: URL(fileURLWithPath: path))).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
  }
  private static func file(_ id: String, _ platform: Platform, _ workDir: URL) -> URL {
    workDir.appendingPathComponent("proofs").appendingPathComponent("\(safeFileName(id)).\(platform.rawValue).json")
  }
  public static func keep(_ p: Proof, workDir: URL) throws {
    let f = file(p.id, p.platform, workDir)
    try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
    try EngineJSON.encoder(pretty: true).encode(p).write(to: f, options: .atomic)
  }
  public enum Standing: String, Sendable { case proven, notProven = "not proven", changedSince = "changed since it was proven", never = "never proven" }
  /// On any platform: proven there and unchanged since.
  public static func standing(of p: Playbook, workDir: URL) -> Standing {
    let kept = [Platform.ios, .android].compactMap { (try? Data(contentsOf: file(p.meta.id, $0, workDir))).flatMap { try? EngineJSON.decoder().decode(Proof.self, from: $0) } }
    guard !kept.isEmpty else { return .never }
    let now = kept.filter { $0.sha256 == hash(p.path) }
    if now.contains(where: \.proven) { return .proven }
    return now.isEmpty && kept.contains(where: \.proven) ? .changedSince : .notProven
  }
}
