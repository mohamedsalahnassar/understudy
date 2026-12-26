import ArgumentParser
import DeviceKit
import Engine
import Foundation
import GovernanceKit
import UnderstudyCore

struct RunCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "run", abstract: "Run playbooks on a device.",
    discussion: "Exit code: 0 passed, 1 a test failed, 2 the run could not be judged (device, model or usage problem), 3 with --ci: everything passed, but a step needs review, 4 blocked: a prerequisite could not be met or the backend was unreachable (the app was not judged). Over several playbooks: 2 > 1 > 4 > 3 > 0.")

  @Argument(help: "Playbook files.") var playbooks: [String]
  @OptionGroup var project: ProjectOptions
  @Option(help: "Device id (default: the first booted device of the playbook's platform).") var device: String?
  @Option(help: "Platform: ios or android.") var platform: Platform?
  @Option(help: "Which models may run: offline, local (default), frontier or auto. frontier and auto can send screenshots to OpenAI or Anthropic.") var policy: ModelPolicy?
  @Option(help: "Only scenarios whose name contains this text.") var scenario: String?
  @Option(name: .customLong("tag"), help: "Only scenarios with this tag (repeatable).") var tags: [String] = []
  @Option(help: ArgumentHelp("Override test data (repeatable).", valueName: "name=value")) var data: [String] = []
  @Flag(help: "Resolve every step again instead of replaying decision memory.") var noMemory = false
  @Flag(help: "Don't write decision memory.") var noRecord = false
  @Flag(help: "Stop with an error instead of calling any model (proves a replay).") var expectZeroModelCalls = false
  @Flag(help: "Allow unmasked screenshots of sensitive fields to reach model providers.") var allowSensitiveScreenshots = false
  @Flag(help: "Refuse playbooks that are unfinished import drafts (@import-todo or TODO(import)).") var strict = false
  @Flag(help: "Skip per-step screenshots and UI trees.") var noEvidence = false
  @Flag(help: "For CI: --json and --strict, merged reports in --output, policy offline unless set.") var ci = false
  @Option(name: .shortAndLong, help: ArgumentHelp("With --ci: folder for junit.xml, ctrf.json, summary.md, summary.json and runs/ (default: \(Brand.workDirName)/ci).", valueName: "dir")) var output: String?
  @Flag(help: "With --ci: exit 0 although a step passed only in another way than the approved one.") var acceptPending = false
  @Flag(help: "Print one JSON object per line: the run events, then a summary.") var json = false
  @Option(help: ArgumentHelp("Tool catalogue to use (default: the first .suite/tools.yaml above the playbook).", valueName: "path")) var tools: String?
  @Option(help: "Environment profile of the tool catalogue (default: the playbook's `env:`, else the first profile).") var env: String?
  @Option(name: .customLong("approve"), help: ArgumentHelp("Allow a tool the catalogue's policy lists under `confirm:` (repeatable).", valueName: "tool")) var approve: [String] = []

  @Option(name: .customLong("assume"), help: ArgumentHelp("Declare a prerequisite already true for this run, e.g. logged-in; the planner neither probes nor satisfies it (repeatable).", valueName: "predicate")) var assume: [String] = []

  @OptionGroup var reports: ReportOptions

  func validate() throws {
    if output != nil, !ci { throw ValidationError("--output needs --ci") }
    try reports.validate(policy: (policy ?? (ci ? .offline : .local)).rawValue)
  }

  func run() async throws {
    // 1 is reserved for "a test failed", so every problem before the first run exits 2.
    if ci {
      do { try Roles.require(.startRun, project: project.root) } catch { warn("\(error)"); throw ExitCode(2) }   // no roles file: everyone
    }
    let ciFolder = output.map(absolute) ?? project.root.appendingPathComponent(Brand.workDirName).appendingPathComponent("ci")
    let out = RunOutput(json: json, ciFolder: ci ? ciFolder : nil)
    var worst: Int32
    do { worst = try await runAll(out) } catch {
      out.problem("\(error)"); worst = 2
      for p in playbooks { out.finished(absolute(p).path, nil, runDir: nil) }      // nothing has run yet when this throws
    }
    if ci, worst == 0, !acceptPending, out.pendingReview > 0 { worst = 3 }
    worst = out.close(exitCode: worst)
    if worst != 0 { throw ExitCode(worst) }
  }

  private func runAll(_ out: RunOutput) async throws -> Int32 {
    try PolicyCLI.preflight(requested: policy ?? (ci ? .offline : .local))     // org policy lock: invalid → exit 2
    let overrides = try Dictionary(data.map(pair), uniquingKeysWith: { $1 })
    // Find every mistake in the files before touching a device.
    let files = playbooks.map { absolute($0).path }
    if ci, let problems = CIGate.problems(files) {
      for f in files {
        warn("error: \(f): \(problems[f] ?? CIGate.sibling)")
        out.finished(f, nil, runDir: nil, reason: problems[f] ?? CIGate.sibling)
      }
      return 2
    }
    for f in files { _ = try RunSession.loadPlaybook(f, strict: strict) }

    var worst: Int32 = 0
    for f in files {
      var request = RunRequest(
        playbookPath: f, deviceId: device, platform: platform, policy: policy ?? (ci ? .offline : .local), useMemory: !noMemory, recordMemory: !noRecord,
        outputRoot: out.ciFolder?.appendingPathComponent("runs").path ?? project.runs.path, memoryRoot: project.memory.path, scenarioFilter: scenario, tagFilter: tags, data: overrides,
        expectZeroModelCalls: expectZeroModelCalls, captureEvidence: !noEvidence)
      request.allowSensitiveScreenshots = allowSensitiveScreenshots
      request.strict = strict || ci
      request.toolsPath = tools.map { absolute($0).path }
      request.toolEnvironment = env
      request.approvedTools = approve.isEmpty ? nil : approve
      request.assumedPredicates = assume.isEmpty ? nil : assume
      out.begin()
      let code = await runOne(request, out)
      worst = RunSession.worse(worst, code)
    }
    return worst
  }

  private func runOne(_ request: RunRequest, _ out: RunOutput) async -> Int32 {
    do {
      let sink = RunDirSink(next: out)
      // Ctrl-C: stop, and still write the report. Twice: give up.
      let run = Task { try await RunSession.execute(request, sink: sink) }
      let presses = Counter()
      let stops = [SIGINT, SIGTERM].map { s in
        signal(s, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: s, queue: .global())
        source.setEventHandler { if presses.next() > 1 { Foundation.exit(130) }; warn("stopping…"); run.cancel() }
        source.resume()
        return source
      }
      defer { stops.forEach { $0.cancel() }; signal(SIGINT, SIG_DFL); signal(SIGTERM, SIG_DFL) }
      let r = try await run.value
      if reports.otlpEndpoint != nil { PolicyCLI.attachLog(workDir: project.root.appendingPathComponent(Brand.workDirName)) }   // the OTLP attempt
      if let dir = sink.runDir { await reports.render(r, runDir: URL(fileURLWithPath: dir)) }
      summary(r, runDir: sink.runDir ?? "", out)
      out.finished(request.playbookPath, r, runDir: sink.runDir)
      return RunSession.exitCode(r.status)
    } catch { out.problem("\(error)"); out.finished(request.playbookPath, nil, runDir: nil); return 2 }
  }

  private func summary(_ r: RunResult, runDir: String, _ out: RunOutput) {
    let ok = r.scenarios.filter { $0.status == .passed }.count
    out.text("""

    \(r.blocked != nil ? "BLOCKED" : r.status.rawValue.uppercased())  \(r.featureName): \(ok)/\(r.scenarios.count) scenarios passed in \(String(format: "%.1f", r.durationMs / 1000)) s
    model calls: \(r.modelCalls), memory hits: \(r.memoryHits)\(r.scenarios.flatMap(\.steps).contains { $0.pendingReview == true } ? "\nNEEDS REVIEW: a step worked only in another way than the approved one" : "")
    \(r.blocked.map { "blocked (\($0.kind.rawValue)): \($0.message)\n" } ?? "")report: \(runDir)/report.html
    """)
  }
}

/// `name=value`
func pair(_ s: String) throws -> (String, String) {
  guard let eq = s.firstIndex(of: "="), eq != s.startIndex else { throw UnderstudyError("usage", "expected name=value, got \"\(s)\"") }
  return (String(s[..<eq]), String(s[s.index(after: eq)...]))
}

final class Counter: @unchecked Sendable {
  private let lock = NSLock(); private var n = 0
  func next() -> Int { lock.withLock { n += 1; return n } }
}

/// Remembers the run folder while passing events on.
final class RunDirSink: RunEventSink, @unchecked Sendable {
  private let lock = NSLock(); private var dir: String?
  private let next: RunEventSink
  init(next: RunEventSink) { self.next = next }
  var runDir: String? { lock.withLock { dir } }
  func emit(_ event: RunEvent) {
    if case let .runStarted(_, d, _) = event { lock.withLock { dir = d } }
    next.emit(event)
  }
}
