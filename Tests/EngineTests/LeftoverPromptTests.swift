import Foundation
import PlaybookKit
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct LeftoverPromptTests {
  private let bench = Bench()
  private func run(_ d: PopupDevice, policy: String? = nil, when: [String] = ["the app is launched"], then: [String] = ["I should see \"WEBDRIVER\""],
                   sink: RunEventSink? = nil, evidence: Bool = true, lateMs: Double = 0) async throws -> RunResult {
    var p = Bench.playbook(when: when, then: then, extra: policy.map { [InterruptionPolicy.key: $0] } ?? [:])
    if then.isEmpty { p.meta.tags = [PlaybookValidator.actionOnlyTag] }
    var r = RunRequest(playbookPath: p.path, policy: .offline, outputRoot: bench.root.path, memoryRoot: bench.root.path)
    r.captureEvidence = evidence
    var timing = Bench.shortWindows; timing.latePromptMs = lateMs
    return try await Runner(device: d, lanes: bench.lanes, memory: nil, sink: sink, timing: timing).run(p, request: r)
  }

  // MARK: Before the run

  @Test(arguments: [(PopupDevice.notifications, nil), (PopupDevice.camera, "dismiss"), (PopupDevice.camera, #"{"access the camera":"dismiss"}"#)] as [(PopupDevice.Dialog, String?)])
  func aPromptLeftOpenIsAnsweredAndReported(_ dialog: PopupDevice.Dialog, _ policy: String?) async throws {
    let d = PopupDevice([dialog], leftover: true)
    let r = try await run(d, policy: policy)
    let first = r.scenarios[0].steps[0]
    #expect(r.status == .passed)
    #expect(d.tapped == ["Don\u{2019}t Allow"])
    #expect((first.interruptions?.count, first.deviation) == (1, .unexpectedScreen))
    #expect(first.message?.hasPrefix("left open by an earlier run: closed the pop-up") == true)
  }

  @Test(arguments: [nil, "fail"] as [String?]) func anUnknownOneIsAnInfrastructureProblem(_ policy: String?) async throws {
    let d = PopupDevice([PopupDevice.camera], leftover: true)
    let r = try await run(d, policy: policy)
    let steps = r.scenarios[0].steps
    #expect((r.status, steps[0].status, steps[0].deviation, steps[1].status) == (.error, .error, .infrastructure, .skipped))
    #expect(steps[0].message?.contains("already open before the run started") == true)
    #expect(steps[0].message?.contains("Access the Camera") == true)
    #expect(steps[0].screenshotPath != nil)
    #expect(d.tapped.isEmpty)
    #expect(d.app.launches == 0)
    #expect(RunSession.exitCode(r.status) == 2)
  }

  @Test func oneThatStaysOpenIsNotTappedForEver() async throws {
    var stuck = PopupDevice.notifications; stuck.staysOpen = true
    let d = PopupDevice([stuck], leftover: true)
    #expect(try await run(d).status == .error)
    #expect(d.tapped.count == 3)
  }

  /// The launch replaces whatever app is on screen, so its dialogs are nobody's business.
  @Test func aDialogOfAnotherAppIsLeftAlone() async throws {
    let d = PopupDevice([PopupDevice.payment], leftover: true)
    let r = try await run(d, policy: "dismiss")
    #expect(d.app.launches > 0)
    #expect(r.scenarios[0].steps[0].message?.contains("left open by an earlier run") != true)
  }

  // MARK: After the last step

  @Test func aPromptAfterTheLastStepIsAnsweredOrFailsTheRun() async throws {
    let d = PopupDevice([PopupDevice.camera], after: 1)
    let closed = try await run(d, policy: "dismiss")
    #expect(closed.status == .passed)
    #expect(d.tapped == ["Don\u{2019}t Allow"])
    #expect(closed.scenarios[0].steps[1].message?.contains("after the last step: closed the pop-up") == true)

    let open = try await run(PopupDevice([PopupDevice.camera], after: 1))
    let last = open.scenarios[0].steps[1]
    #expect((open.status, last.status, last.deviation) == (.error, .error, .infrastructure))
    #expect(last.message?.contains("the step itself passed, but a system prompt is open") == true)
  }

  @Test func aPromptThatTakesAMomentAfterALastActionIsSeen() async throws {
    let d = PopupDevice([PopupDevice.camera], after: 6)
    let r = try await run(d, when: ["the app is launched", "I tap \"Login\""], then: [], lateMs: 10_000)
    #expect((r.status, r.scenarios[0].steps[1].deviation) == (.error, .infrastructure), "\(r.scenarios[0].steps.map { "\($0.status) \($0.deviation) \($0.message ?? "")" })")
  }

  /// What the test found stays the result; the prompt is only a warning on top.
  @Test func aFailedRunStaysFailed() async throws {
    let log = Recorder()
    let r = try await run(PopupDevice([PopupDevice.camera], after: 1), then: ["I should see \"Camera\""], sink: log)
    #expect(r.status == .failed)
    #expect(log.events.contains { if case let .log("warn", m) = $0 { return m.contains("still open after the run") } else { return false } })
  }

  // MARK: Evidence

  @Test func everyClosedPopupHasAPicture() async throws {
    let r = try await run(PopupDevice([PopupDevice.notifications, PopupDevice.camera], leftover: true), policy: "dismiss")
    let shots = r.scenarios[0].steps.flatMap { $0.interruptions ?? [] }.compactMap(\.screenshotPath)
    #expect(shots == ["steps/popup-01.png", "steps/popup-02.png"])
    let dir = bench.root.appendingPathComponent(r.runId)
    for s in shots { #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(s).path)) }
    #expect(try String(contentsOf: dir.appendingPathComponent("report.html"), encoding: .utf8).contains("src=\"steps/popup-02.png\""))
    let none = try await run(PopupDevice([PopupDevice.notifications], leftover: true), evidence: false)
    #expect(none.scenarios[0].steps[0].interruptions?.first?.screenshotPath == nil)
    #expect(none.scenarios[0].steps[0].interruptions?.count == 1)
  }
}

@Suite struct ImportDraftRunTests {
  static let body = """
    # Feature: Draft
    `@import-todo`
    ## Scenario: One
    * Given the app is launched
    <!-- # TODO(import): waits for an element that is not named -->
    * Then I should see "WEBDRIVER"
    """
  private func file(_ b: Bench, _ body: String) throws -> String {
    let f = b.root.appendingPathComponent("draft.feature.md")
    try FileManager.default.createDirectory(at: b.root, withIntermediateDirectories: true)
    try Data(("---\nid: draft\napp: {ios: org.wdiodemoapp}\n---\n" + body).utf8).write(to: f)
    return f.path
  }
  private func execute(_ b: Bench, _ path: String, strict: Bool?, sink: RunEventSink? = nil) async throws -> RunResult {
    var r = RunRequest(playbookPath: path, policy: .offline, outputRoot: b.root.appendingPathComponent("runs").path, memoryRoot: b.root.path)
    r.strict = strict
    return try await RunSession.execute(r, sink: sink, provider: SimulatedDeviceProvider(), timing: Bench.shortWindows)
  }

  @Test func aDraftRunsWithALoudWarning() async throws {
    let b = Bench(), log = Recorder()
    let r = try await execute(b, file(b, Self.body), strict: nil, sink: log)
    #expect(r.status == .passed)
    #expect(r.warnings?.first?.contains("UNFINISHED IMPORT DRAFT (1 open TODO(import) note, 1 of 1 scenarios tagged @import-todo)") == true, "\(r.warnings ?? [])")
    #expect(log.events.contains { if case let .log("warn", m) = $0 { return m.contains("UNFINISHED IMPORT DRAFT") } else { return false } })
    let dir = b.root.appendingPathComponent("runs").appendingPathComponent(r.runId)
    for f in ["report.html", "summary.md", "junit.xml", "ctrf.json"] {
      #expect(try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8).contains("UNFINISHED IMPORT DRAFT"), "\(f)")
    }
  }

  @Test func strictRefusesADraftBeforeTouchingTheDevice() async throws {
    let b = Bench(), log = Recorder()
    let noteOnly = Self.body.replacingOccurrences(of: "`@import-todo`", with: "")
    for body in [Self.body, noteOnly] {
      let path = try file(b, body)
      await #expect(throws: UnderstudyError.self) { try await execute(b, path, strict: true, sink: log) }
      #expect(throws: UnderstudyError.self) { try RunSession.loadPlaybook(path, strict: true) }
    }
    #expect(log.events.isEmpty)
    let finished = try file(b, noteOnly.replacingOccurrences(of: "TODO(import)", with: "Original"))
    let r = try await execute(b, finished, strict: true)
    #expect(r.status == .passed)
    #expect(r.warnings == nil)
  }
}
