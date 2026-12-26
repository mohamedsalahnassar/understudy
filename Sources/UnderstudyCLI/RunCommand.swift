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
  @Option(name: .customLong("device"), help: "Device id or name (default: the first booted device of the playbook's platform). Repeat it to run on several at the same time.") var devices: [String] = []
  @Option(help: ArgumentHelp("Run on up to this many booted devices at the same time, one playbook each.", valueName: "n")) var parallel: Int?
  @Option(help: ArgumentHelp("Run only this part of the playbooks, to spread them over several Macs.", valueName: "i/n")) var shard: String?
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
    if let parallel, !(1...16).contains(parallel) { throw ValidationError("--parallel must be from 1 to 16") }
    if parallel != nil, !devices.isEmpty { throw ValidationError("use either --parallel or --device") }
    if Set(devices).count != devices.count { throw ValidationError("the same --device is named twice") }
    _ = try Self.part(shard)
    if output != nil, !ci { throw ValidationError("--output needs --ci") }
    try reports.validate(policy: (policy ?? (ci ? .offline : .local)).rawValue)
  }

  /// "2/3" -> the second of three parts.
  static func part(_ s: String?) throws -> (i: Int, n: Int)? {
    guard let s else { return nil }
    let p = s.split(separator: "/", omittingEmptySubsequences: false).compactMap { Int($0) }
    guard p.count == 2, p[1] >= 1, p[1] <= 1000, (1...p[1]).contains(p[0]) else { throw ValidationError("--shard must look like 1/3") }
    return (p[0], p[1])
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
    var files = playbooks.map { absolute($0).path }
    if let part = try Self.part(shard) {
      // By name, so that every Mac cuts the same list the same way.
      files = files.sorted().enumerated().filter { $0.offset % part.n == part.i - 1 }.map(\.element)
      out.text("part \(part.i) of \(part.n): \(files.count) of \(playbooks.count) playbooks")
    }
    out.order = files
    if ci, let problems = CIGate.problems(files) {
      for f in files {
        warn("error: \(f): \(problems[f] ?? CIGate.sibling)")
        out.finished(f, nil, runDir: nil, reason: problems[f] ?? CIGate.sibling)
      }
      return 2
    }
    var platforms: [String: Platform] = [:]
    for f in files { let p = try RunSession.loadPlaybook(f, strict: strict); platforms[f] = platform ?? RunSession.platform(of: p) }

    @Sendable func request(_ f: String, _ device: String?) -> RunRequest {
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
      return request
    }

    // Ctrl-C: stop, and still write the report. Twice: give up.
    let stop = StopSwitch()
    defer { stop.end() }

    if devices.count <= 1, (parallel ?? 1) <= 1 {
      var worst: Int32 = 0
      for f in files {
        out.begin()
        worst = RunSession.worse(worst, await runOne(request(f, devices.first), out, device: nil, stop))
      }
      return worst
    }
    let workers = try await DevicePool.choose(named: devices, upTo: parallel ?? 0, platforms: Set(platforms.values))
    let queue = WorkQueue(files.map { ($0, platforms[$0]!) })
    out.text("\(files.count) playbooks on \(workers.count) devices: \(workers.map(\.name).joined(separator: ", "))")
    return try await withThrowingTaskGroup(of: Int32.self) { group in
      for d in workers {
        group.addTask {
          var worst: Int32 = 0
          while let f = queue.next(for: d.platform) { worst = RunSession.worse(worst, await runOne(request(f, d.id), out, device: d, stop)) }
          return worst
        }
      }
      return try await group.reduce(0) { RunSession.worse($0, $1) }
    }
  }

  private func runOne(_ request: RunRequest, _ out: RunOutput, device: DeviceInfo?, _ stop: StopSwitch) async -> Int32 {
    do {
      let sink = RunDirSink(next: device.map { DeviceSink(out: out, device: $0) } ?? out)
      let r = try await stop.run { try await RunSession.execute(request, sink: sink) }
      if reports.otlpEndpoint != nil { PolicyCLI.attachLog(workDir: project.root.appendingPathComponent(Brand.workDirName)) }   // the OTLP attempt
      if let dir = sink.runDir { await reports.render(r, runDir: URL(fileURLWithPath: dir)) }
      summary(r, runDir: sink.runDir ?? "", out, device)
      out.finished(request.playbookPath, r, runDir: sink.runDir)
      return RunSession.exitCode(r.status)
    } catch { out.problem("\(device.map { "[\($0.name)] " } ?? "")\(error)"); out.finished(request.playbookPath, nil, runDir: nil, reason: device == nil ? nil : "\(error)"); return 2 }
  }

  private func summary(_ r: RunResult, runDir: String, _ out: RunOutput, _ device: DeviceInfo?) {
    let ok = r.scenarios.filter { $0.status == .passed }.count
    out.text("""

    \(r.blocked != nil ? "BLOCKED" : r.status.rawValue.uppercased())  \(r.featureName): \(ok)/\(r.scenarios.count) scenarios passed in \(String(format: "%.1f", r.durationMs / 1000)) s
    model calls: \(r.modelCalls), memory hits: \(r.memoryHits)\(r.scenarios.flatMap(\.steps).contains { $0.pendingReview == true } ? "\nNEEDS REVIEW: a step worked only in another way than the approved one" : "")
    \(r.blocked.map { "blocked (\($0.kind.rawValue)): \($0.message)\n" } ?? "")report: \(runDir)/report.html
    """, device: device)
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

/// Ctrl-C and `kill` stop every run that is going on, so that each still writes its report. A second time ends at once.
final class StopSwitch: @unchecked Sendable {
  private let lock = NSLock(), presses = Counter()
  private var going: [Int: @Sendable () -> Void] = [:], next = 0, stopped = false
  private var sources: [DispatchSourceSignal] = []

  init() {
    sources = [SIGINT, SIGTERM].map { s in
      signal(s, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: s, queue: .global())
      source.setEventHandler { [weak self] in
        guard let self else { return }
        if self.presses.next() > 1 { Foundation.exit(130) }
        warn("stopping…")
        self.lock.withLock { self.stopped = true; return Array(self.going.values) }.forEach { $0() }
      }
      source.resume()
      return source
    }
  }
  func end() { sources.forEach { $0.cancel() }; sources = []; signal(SIGINT, SIG_DFL); signal(SIGTERM, SIG_DFL) }

  func run<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
    let t = Task { try await body() }
    let id: Int = lock.withLock { next += 1; going[next] = { t.cancel() }; if stopped { t.cancel() }; return next }
    defer { lock.withLock { going[id] = nil } }
    return try await t.value
  }
}

/// Marks the lines of one device among several.
final class DeviceSink: RunEventSink {
  private let out: RunOutput, device: DeviceInfo
  init(out: RunOutput, device: DeviceInfo) { self.out = out; self.device = device }
  func emit(_ event: RunEvent) { out.emit(event, device: device) }
}

final class WorkQueue: @unchecked Sendable {
  private let lock = NSLock(); private var left: [(file: String, platform: Platform)]
  init(_ items: [(String, Platform)]) { left = items.map { ($0.0, $0.1) } }
  func next(for platform: Platform) -> String? {
    lock.withLock { left.firstIndex { $0.platform == platform }.map { left.remove(at: $0).file } }
  }
}

enum DevicePool {
  static func choose(named: [String], upTo n: Int, platforms: Set<Platform>) async throws -> [DeviceInfo] {
    if EngineGovernance.isLocked { throw UnderstudyError("parallel", "an organisation policy is in force, and its log of connections follows one run at a time: run without --parallel, or use --shard on several Macs") }
    return try await pick(from: Factory.listDevices().devices, named: named, upTo: n, platforms: platforms)
  }
  static func pick(from all: [DeviceInfo], named: [String], upTo n: Int, platforms: Set<Platform>) throws -> [DeviceInfo] {
    var out: [DeviceInfo] = []
    if named.isEmpty {
      // A physical phone is only used when it is named.
      let ready = all.filter { $0.state.lowercased() == "booted" && platforms.contains($0.platform) && ($0.platform == .ios || $0.id.hasPrefix("emulator-")) }
      // One of each platform first, so that no playbook is left without a device.
      for p in platforms.sorted(by: { $0.rawValue < $1.rawValue }) { if let d = ready.first(where: { $0.platform == p }) { out.append(d) } }
      for d in ready where out.count < n && !out.contains(where: { $0.id == d.id }) { out.append(d) }
      if out.count < n { warn("only \(out.count) booted \(out.count == 1 ? "device" : "devices") for --parallel \(n); start more, or name them with --device to have them started") }
    } else {
      for name in named {
        guard let d = all.first(where: { $0.id == name }) ?? all.first(where: { $0.name == name }) else { throw UnderstudyError("no-device", "no device \"\(name)\"; `\(Brand.cliName) devices` lists them") }
        guard !out.contains(where: { $0.id == d.id }) else { throw UnderstudyError("no-device", "\"\(name)\" names a device that is already in the list") }
        out.append(d)
      }
    }
    for p in platforms where !out.contains(where: { $0.platform == p }) { throw UnderstudyError("no-device", "no \(p.rawValue) device for the \(p.rawValue) playbooks; boot one, or name one with --device") }
    return out
  }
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
