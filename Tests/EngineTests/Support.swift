import Foundation
import Testing
import UnderstudyCore
@testable import Engine

/// The four phrasings these tests use, so the engine is tested without depending on ModelKit's wording.
struct PhraseDecider: StepDecider {
  let name = "phrases"
  func decide(_ ctx: StepContext) async throws -> (StepIntent, ModelUsage) {
    let u = ModelUsage(provider: "heuristic", lane: .heuristic, latencyMs: 0)
    let t = ctx.step.text
    let q = t.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element)
    if t.hasPrefix("the app is launched") { return (.act([PlannedAction(kind: .launch)]), u) }
    if t.hasPrefix("I tap "), let x = q.first { return (.act([PlannedAction(kind: .tap, identifier: x, label: x)]), u) }
    if t.hasPrefix("I enter "), q.count == 2 { return (.act([PlannedAction(kind: .type, identifier: q[1], label: q[1], text: q[0])]), u) }
    if t.hasPrefix("I should see "), let x = q.first { return (.assert(Assertion(kind: .visible, target: x, statement: t)), u) }
    if t.hasPrefix("I should not see "), let x = q.first { return (.assert(Assertion(kind: .notVisible, target: x, statement: t)), u) }
    return (.unsupported(reason: "unknown phrasing"), u)
  }
}

final class StubTree: StepDecider, @unchecked Sendable {
  let name = "stub-tree"
  private let lock = NSLock()
  private var _seen: [StepContext] = []
  var seen: [StepContext] { lock.withLock { _seen } }
  let answer: @Sendable (StepContext) throws -> StepIntent
  init(_ answer: @escaping @Sendable (StepContext) throws -> StepIntent) { self.answer = answer }
  func decide(_ ctx: StepContext) async throws -> (StepIntent, ModelUsage) {
    lock.withLock { _seen.append(ctx) }
    return (try answer(ctx), ModelUsage(provider: "stub-tree", lane: .tree, latencyMs: 1))
  }
}

final class StubJudge: AssertionJudge, @unchecked Sendable {
  let name = "stub-judge"
  private let lock = NSLock()
  private var _seen: [(Assertion, UITree)] = []
  var seen: [(Assertion, UITree)] { lock.withLock { _seen } }
  let passes: Bool
  init(passes: Bool) { self.passes = passes }
  func judge(_ a: Assertion, tree: UITree, screenshot: Screenshot?) async throws -> (Verdict, ModelUsage) {
    lock.withLock { _seen.append((a, tree)) }
    return (Verdict(passed: passes, reason: "stub"), ModelUsage(provider: "stub-judge", lane: .judge, latencyMs: 1))
  }
}

struct StubVision: VisionGrounder {
  let name = "stub-vision"
  let point: Point?
  func ground(instruction: String, screenshot: Screenshot, screenSize: Point) async throws -> (Point?, ModelUsage) {
    (point, ModelUsage(provider: "stub-vision", lane: .vision, latencyMs: 1))
  }
}

final class Recorder: RunEventSink, @unchecked Sendable {
  private let lock = NSLock(); private var _events: [RunEvent] = []
  var events: [RunEvent] { lock.withLock { _events } }
  func emit(_ event: RunEvent) { lock.withLock { _events.append(event) } }
}

/// A scratch project folder plus shortcuts to run a playbook in it.
final class Bench {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("engine-tests-\(UUID().uuidString)")
  var device = SimulatedDevice()
  var lanes = Lanes(heuristic: PhraseDecider())
  var secrets = SecretResolver(useKeychain: false)
  var timing = Bench.shortWindows
  deinit { try? FileManager.default.removeItem(at: root) }

  static let login = ["the app is launched", "I tap \"Login\"", "I enter \"test@webdriver.io\" into the \"input-email\" field",
                      "I enter \"Test1234!\" into the \"input-password\" field", "I tap \"button-LOGIN\""]

  static func playbook(when: [String] = login, then: [String] = ["I should see \"Success\""], data: [String: String] = [:],
                       extra: [String: String] = [:], copies: Int = 1) -> Playbook {
    let steps = when.enumerated().map { PlaybookStep(keyword: .when, effectiveKeyword: .when, text: $1, line: $0 + 1) }
      + then.enumerated().map { PlaybookStep(keyword: .then, effectiveKeyword: .then, text: $1, line: when.count + $0 + 1) }
    let scenarios = (1...copies).map { PlaybookScenario(name: copies == 1 ? "Login" : "Login \($0)", tags: ["@smoke"], line: 1, steps: steps) }
    return Playbook(path: "/p/login.feature.md", meta: PlaybookMeta(id: "wdio.login", app: ["ios": "org.wdiodemoapp"], platforms: [.ios], data: data, extra: extra),
                    featureName: "Login", scenarios: scenarios)
  }

  static var shortWindows: EngineTiming {
    var t = EngineTiming(); t.assertWindowMs = 120; t.resolveWindowMs = 120; t.pollMs = 10; t.latePromptMs = 120; return t
  }

  var memory: DecisionMemory { DecisionMemory(root: root.appendingPathComponent("memory"), playbookId: "wdio.login") }

  func run(_ p: Playbook, sink: RunEventSink? = nil, _ tweak: (inout RunRequest) -> Void = { _ in }) async throws -> RunResult {
    var r = RunRequest(playbookPath: p.path, policy: .offline, outputRoot: root.appendingPathComponent("runs").path, memoryRoot: root.appendingPathComponent("memory").path)
    tweak(&r)
    return try await Runner(device: device, lanes: lanes, memory: memory, sink: sink, secrets: secrets, timing: timing).run(p, request: r)
  }
  func dir(_ r: RunResult) -> URL { root.appendingPathComponent("runs").appendingPathComponent(r.runId) }
  /// Every byte the run left on disk, as text.
  func everythingWritten() -> String {
    let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
    return e.compactMap { ($0 as? URL).flatMap { $0.pathExtension == "png" ? nil : try? String(contentsOf: $0, encoding: .utf8) } }.joined(separator: "\n")
  }
}
