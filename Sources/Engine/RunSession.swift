// One run from a RunRequest: parse, validate, pick the device, build the lanes, run.
import Foundation
import GovernanceKit
import PlaybookKit
import UnderstudyCore

public enum RunSession {
  /// `strict` also refuses unfinished import drafts.
  public static func loadPlaybook(_ path: String, strict: Bool = false) throws -> Playbook {
    let p = try PlaybookParser.parse(fileAt: URL(fileURLWithPath: path))
    let errors = problems(p)
    guard errors.isEmpty else { throw UnderstudyError("invalid-playbook", errors.joined(separator: "\n")) }
    if strict { try refuseDraft(p) }
    return p
  }

  /// Everything that makes a playbook unfit to run: its form, its stubs and its use of the engine's own tools.
  public static func problems(_ p: Playbook) -> [String] {
    var out = PlaybookValidator.validate(p)
    let file = (p.path as NSString).lastPathComponent
    var stubs: StubConfig?
    do { stubs = try StubConfig(p.meta.extra[StubConfig.key]) } catch { out.append("\(file): \((error as? UnderstudyError)?.message ?? "\(error)")") }
    let hasStubs = stubs != nil
    for (id, a) in (p.meta.assertions ?? [:]).sorted(by: { $0.key < $1.key }) {
      if let t = a.tool, let why = AppTools.problem(t, args: a.args, hasStubs: hasStubs) { out.append("\(file): assertions.\(id): \(why)") }
    }
    for c in (p.meta.setup ?? []) + (p.meta.teardown ?? []) where c.tool.hasPrefix("app.") { out.append("\(file): `\(c.tool)` only reads, so it belongs in `assertions`, not in setup or teardown") }
    if !hasStubs, ((p.meta.launchArguments ?? []) + (p.meta.launchEnvironment ?? [:]).values).contains(where: { $0.contains("{{stubs.") }) {
      out.append("\(file): `launch` uses {{stubs.…}}, but the front-matter has no `stubs`")
    }
    return out
  }

  static func refuseDraft(_ p: Playbook) throws {
    if let why = ImportTodos.problem(in: p) {
      throw UnderstudyError("import-todo", "\(p.path): \(why). Strict mode does not run drafts: finish the notes and remove the tag first")
    }
  }

  /// The platform a run uses when none is asked for.
  public static func platform(of playbook: Playbook) -> Platform {
    playbook.meta.platforms.first ?? (playbook.meta.app["ios"] != nil ? .ios : .android)
  }

  public static func execute(_ request: RunRequest, sink: RunEventSink? = nil, secrets: SecretResolver = SecretResolver(),
                             provider: DeviceProvider? = nil, lanes: Lanes? = nil, timing: EngineTiming = EngineTiming(),
                             tools: ToolAccess? = nil,
                             confirm: @escaping @Sendable (String) -> Bool = GuardConfirm.terminal) async throws -> RunResult {
    var request = request
    try EngineGovernance.cap(&request)        // org policy lock: refuses when invalid, lowers a policy above its cap
    let playbook = try loadPlaybook(request.playbookPath, strict: request.strict == true)
    var tools = tools ?? (ToolAccess.needed(by: playbook) ? ToolAccess.discover(for: playbook, request: request) : .none)
    let platform = request.platform ?? Self.platform(of: playbook)
    let devices = try provider ?? Factory.deviceProvider(for: platform)
    let id: String
    if let d = request.deviceId { id = d } else {
      guard let d = try await devices.listDevices().first(where: { $0.platform == platform && $0.state.lowercased() == "booted" }) else {
        throw UnderstudyError("no-device", "no booted \(platform.rawValue) device; boot one or pass --device")
      }
      id = d.id
    }
    // Every action of this run, authored, replayed, from a prerequisite playbook or from an exploring agent, passes the action guard.
    let rules = try GuardRules.load(playbook: URL(fileURLWithPath: playbook.path), toolsPath: request.toolsPath)
    tools = tools.guarded(rules: rules, confirm: confirm)       // tool calls pass the same rules
    let device = GuardedDriver(try await devices.driver(for: id), rules: rules, confirm: confirm)
    let runner = Runner(device: device, lanes: try lanes ?? Factory.lanes(for: request.policy),
                        memory: DecisionMemory(root: URL(fileURLWithPath: request.memoryRoot), playbookId: playbook.meta.id),
                        sink: sink, secrets: secrets, timing: timing, tools: tools)
    do {
      let r = try await runner.run(playbook, request: request)
      await tools.shutdown?()
      // A run that leaves a step out on purpose says nothing about the app, so it is no evidence.
      if request.omitLastAction != true { RunEvidence.sealQuietly(r, outputRoot: request.outputRoot) }    // audit records and run manifest; never changes the result
      return r
    } catch { await tools.shutdown?(); throw error }
  }

  /// 0 passed, 1 failed, 2 could not be judged, 4 blocked (a prerequisite or the environment stopped it; `status` is
  /// `.skipped` only then). 3 (needs review) is decided by the CLI.
  public static func exitCode(_ s: Status) -> Int32 {
    switch s { case .passed: return 0; case .failed: return 1; case .error: return 2; case .skipped: return 4 }
  }

  /// The code of several runs: 2 error > 1 fail > 4 blocked > 3 needs review > 0 pass.
  public static func worse(_ a: Int32, _ b: Int32) -> Int32 {
    func rank(_ c: Int32) -> Int { switch c { case 0: return 0; case 3: return 1; case 4: return 2; case 1: return 3; default: return 4 } }
    return rank(a) >= rank(b) ? a : b
  }
}
