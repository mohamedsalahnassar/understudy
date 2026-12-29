// Runs a playbook: scenarios → steps, evidence, events, result, reports.
import Foundation
import DeviceKit
import PlaybookKit
import UnderstudyCore

public final class Runner: @unchecked Sendable {
  private let device: DeviceDriver
  private let lanes: Lanes
  private let memory: DecisionMemory?
  private let sink: RunEventSink?
  private let secrets: SecretResolver
  private let timing: EngineTiming
  private let tools: ToolAccess
  private let depth: Int
  private let chain: [String]
  /// A provider playbook records into the App Map of the run that started it, so neither overwrites the other.
  private var sharedAppMap: AppMapStore?

  /// `tools` gives the run its tool catalogue and prerequisite recipes; `.none` keeps a run free of both.
  public convenience init(device: DeviceDriver, lanes: Lanes, memory: DecisionMemory?, sink: RunEventSink?,
              secrets: SecretResolver = SecretResolver(), timing: EngineTiming = EngineTiming(), tools: ToolAccess = .none) {
    self.init(device: device, lanes: lanes, memory: memory, sink: sink, secrets: secrets, timing: timing, tools: tools, depth: 0, chain: [])
  }
  init(device: DeviceDriver, lanes: Lanes, memory: DecisionMemory?, sink: RunEventSink?, secrets: SecretResolver,
       timing: EngineTiming, tools: ToolAccess, depth: Int, chain: [String]) {
    self.device = device; self.lanes = lanes; self.memory = memory; self.sink = sink
    self.secrets = secrets; self.timing = timing; self.tools = tools; self.depth = depth; self.chain = chain
  }

  /// Throws only when no result can exist at all (nothing to run, missing secret, unwritable output).
  /// Everything that goes wrong on the device ends up in the returned result.
  public func run(_ playbook: Playbook, request: RunRequest) async throws -> RunResult {
    let platform = device.info.platform
    guard let appId = playbook.meta.app[platform.rawValue] else {
      throw UnderstudyError("app", "\(playbook.path): front-matter has no app id for \(platform.rawValue)")
    }
    if request.strict == true { try RunSession.refuseDraft(playbook) }
    let interruptions = try InterruptionPolicy(playbook.meta.extra[InterruptionPolicy.key])
    let scenarios = Self.select(playbook.scenarios, request, playbookTags: playbook.meta.tags)
    guard !scenarios.isEmpty else { throw UnderstudyError("filter", "no scenario in \(playbook.path) matches the filters") }
    let data = try TemplateData(meta: playbook.meta.data, overrides: request.data,
                                usedIn: scenarios.flatMap(\.steps).flatMap { [$0.text, $0.docString ?? ""] + ($0.dataTable ?? []).flatMap { $0 } },
                                resolver: secrets)

    let safeID = data.mask(playbook.meta.id)
    var info = device.info
    info.id = data.mask(info.id); info.name = data.mask(info.name); info.osVersion = data.mask(info.osVersion)
    let started = Date(), t0 = Clock.monoMs()
    let runDir = try Self.makeRunDir(root: URL(fileURLWithPath: request.outputRoot), playbookId: safeID, at: started)
    if depth == 0 { (device as? GuardedDriver)?.attachLog(runDir.appendingPathComponent("guard.jsonl")); EngineGovernance.attach(runDir: runDir) }
    let events = MultiEventSink([try FileEventSink(url: runDir.appendingPathComponent("events.jsonl")), sink])
    let log: (String, String) -> Void = { events.emit(.log(level: $0, message: data.mask($1))) }
    let runId = runDir.lastPathComponent
    events.emit(.runStarted(runId: runId, runDir: runDir.path, device: info))

    var warnings: [String] = []
    if let draft = ImportTodos.problem(in: playbook) { warnings.append(draft); log("warn", draft) }

    // Both live next to `memory/` in the work folder of the project.
    let workDir = URL(fileURLWithPath: request.memoryRoot).deletingLastPathComponent()
    let appMap = sharedAppMap ?? AppMapStore(root: workDir, appId: appId, platform: platform)
    let state = RunState(device: device, lanes: lanes, memory: safeID == playbook.meta.id ? memory : nil, request: request, playbook: playbook,
                         data: data, timing: timing, appId: appId, interruptions: interruptions,
                         runDir: request.captureEvidence ? runDir : nil, appMap: appMap, proposals: ProposalStore(root: workDir), log: log)
    var proposals: [Proposal] = []
    let reset = ResetPolicy(playbook.meta.extra["reset"])
    if reset != .none, let limit = Factory.resetLimitation(for: platform) { log("warn", limit) }
    var results: [ScenarioResult] = []
    var index = 0, memoryHits = 0, fatal = false, needsLaunch = true

    // Tools, launch arguments, the device session.
    let usesTools = ToolAccess.needed(by: playbook)
    let caller = ToolCaller(access: tools, scope: ToolScope.forRun(playbook, request: request, scenario: scenarios.first), log: log)
    var stubs: StubServer?
    if let config = try StubConfig(playbook.meta.extra[StubConfig.key], fill: { data.reveal(data.engineText(caller.scope.fill($0))) }) {
      let calls = SessionLog(runDir.appendingPathComponent("stubs.jsonl"))
      let server = try StubServer(config) { calls.write("\($0.status)", data.mask("\($0.method) \($0.path) \u{2192} \($0.by)")) }
      try await server.start()
      stubs = server
      try await AppData.reachPort(server.port, from: device.info)
      caller.scope.stubs = ["url": server.url, "port": String(server.port)]
      log("info", "stub server on \(server.url), \(config.routes.count) \(config.routes.count == 1 ? "route" : "routes")\(config.upstream == nil ? "" : ", the rest goes to the upstream")")
    }
    let target = device.info
    defer { if let s = stubs { s.stop(); Task { await AppData.leavePort(s.port, from: target) } } }
    caller.own = { [stubs] in try await AppTools.call($0, $1, app: appId, device: target, stubs: stubs) }
    state.launchArguments = (playbook.meta.launchArguments ?? []).map(caller.scope.fill)
    state.launchEnvironment = caller.scope.fill(playbook.meta.launchEnvironment ?? [:])
    let sessionKey = PrerequisiteSession.key(device: device.info.id, app: appId, arguments: state.launchArguments, environment: state.launchEnvironment)
    state.onReset = { PrerequisiteSession.shared.clear(sessionKey) }
    if usesTools {
      tools.setAuditFile?(runDir.appendingPathComponent("tools.jsonl"))
      if let problem = tools.problem, tools.catalog == nil { log("warn", "no tool catalogue: \(problem)") }
      if let problem = tools.recipeProblem { warnings.append(problem); log("warn", problem) }
      for w in PlaybookValidator.warnings(playbook, knownTools: await caller.knownTools()) { warnings.append(w); log("warn", w) }
    }
    var blocked: BlockedReason?
    var plan: RunPlan?
    var setupCalls: [ToolCallRecord] = []

    state.warmIfAnyStepLacksMemory(scenarios)

    // A prompt that an earlier run left open would be in the way of every step, and says nothing about this playbook.
    var leftover = await state.clearSystemPrompts()

    // Prerequisites and setup happen once, before the first step, on the launched app.
    var earlyLaunchFailure: StepFailure?
    let requires = Planner.predicates(playbook.meta.requires, caller.scope)
    let planner = Planner(.init(state: state, access: tools, tools: caller, sessionKey: sessionKey, depth: depth, chain: chain + [playbook.meta.id],
                                runProvider: { [self] prov in await self.runProvider(prov, request: request, runDir: runDir, appMap: appMap) },
                                assumed: Planner.predicates(request.assumedPredicates ?? [], caller.scope)))
    let launchedEarly = !requires.isEmpty || !(playbook.meta.setup ?? []).isEmpty
    if launchedEarly {
      if let open = leftover.open {
        earlyLaunchFailure = .infrastructure("a system prompt was already open before the run started: \(open)")
      } else {
        do { try await state.launch(reset: reset != .none) } catch { earlyLaunchFailure = error as? StepFailure ?? .infrastructure("\(error)") }
      }
      needsLaunch = false
      if earlyLaunchFailure == nil, !requires.isEmpty {
        let preview = planner.preview(requires)
        events.emit(.plan(mask(preview, data)))
        let (done, why) = await planner.execute(requires)
        plan = mask(done, data)
        events.emit(.plan(plan!))
        if let why { blocked = mask(why, data); log("warn", "blocked: \(blocked!.message)") }
      }
      if earlyLaunchFailure == nil, blocked == nil {
        for inv in playbook.meta.setup ?? [] {
          let r = await caller.call(inv.tool, inv.args, .prerequisite)
          setupCalls.append(r)
          guard r.ok else {
            let env = r.isEnvironmentError
            blocked = BlockedReason(kind: env ? .environment : r.isPolicyDenial ? .policy : .prerequisite,
                                    message: data.mask("setup \(r.tool) failed: \(r.isPolicyDenial ? r.policy ?? "denied" : r.error ?? "no reason given")"), tool: r.tool)
            log("warn", "blocked: \(blocked!.message)")
            break
          }
        }
      }
    }

    for (number, sc) in scenarios.enumerated() {
      let st0 = Clock.monoMs()
      events.emit(.scenarioStarted(name: data.displayText(sc.name)))
      state.typedSecret = false
      state.usedKeys = []; state.learnedKeys = []; state.seenNow = [:]; state.lastActedOn = nil
      appMap.startTrail()
      var suggested: [Proposal] = []
      var steps: [StepResult] = [], status = Status.passed, history: [String] = [], assertions = 0, isPlaybookFault = false
      var launchFailure: StepFailure? = number == 0 ? earlyLaunchFailure : nil
      if !fatal, blocked == nil, needsLaunch || (reset == .perScenario && !(number == 0 && launchedEarly)) {
        if let open = leftover.open {
          launchFailure = .infrastructure("a system prompt was already open before the run started: \(open)")
        } else {
          do { try await state.launch(reset: reset == .perScenario || (reset == .once && results.isEmpty)) } catch {
            launchFailure = error as? StepFailure ?? .infrastructure("\(error)")
          }
        }
        needsLaunch = false
      }
      let omitted = request.omitLastAction == true ? Prover.lastAction(sc.steps) : nil
      for (position, step) in sc.steps.enumerated() {
        index += 1
        let display = data.displayText(step.text)
        var r = StepResult(index: index, keyword: Self.keyword(step.keyword), text: display, line: step.line, status: .skipped)
        if position == omitted {
          r.message = Prover.omittedNote
          steps.append(r); events.emit(.stepFinished(r))
          continue
        }
        if blocked == nil, status == .passed, !fatal, launchFailure == nil,
           let special = await typedStep(step, display: display, state: state, caller: caller, index: index, runDir: runDir) {
          // A typed backend check or a capture: no lane decides it.
          events.emit(.stepStarted(index: index, text: "\(r.keyword) \(display)"))
          r = special.result
          if let b = special.blocked { blocked = b; log("warn", "blocked: \(b.message)") }
          if let w = special.warning { warnings.append(w); log("warn", w) }
          if r.status == .passed, special.asserts { assertions += 1 }
          if r.status != .passed, special.blocked == nil { status = r.status; fatal = r.status == .error }
          history.append(display)
          steps.append(r)
          events.emit(.stepFinished(r))
          continue
        }
        if blocked == nil, status == .passed, !fatal {
          events.emit(.stepStarted(index: index, text: "\(r.keyword) \(display)"))
          let s0 = Clock.monoMs()
          func executor() -> StepExecutor {
            StepExecutor(state: state, step: data.engineStep(step), display: display, scenario: data.engineText(sc.name), history: history,
                         upcoming: sc.steps[(position + 1)...].map(data.engineStep))
          }
          var exec = executor(), hasEvidence = false
          do {
            if let f = launchFailure { throw f }
            try Task.checkCancellation()
            try await exec.run()
            r.status = .passed; r.message = exec.message.map(data.mask)
          } catch {
            var f = error as? StepFailure ?? .infrastructure("\(error)")
            // Stopping interrupts whatever was going on, which then fails with an error of its own.
            if Task.isCancelled, f.status == .error { f = .infrastructure("stopped by user") }
            r.status = f.status; r.deviation = f.deviation; r.message = data.mask(f.message)
            // The app was restarted since a remembered prerequisite was made true, and may have forgotten it. Nothing has been done or
            // checked yet, so making it true again and repeating this step is what a run on its own would have done.
            if number == 0, launchFailure == nil, f.status == .failed, f.deviation != .appStopped, assertions == 0, exec.outcomes.isEmpty,
               steps.allSatisfy({ $0.actions.allSatisfy { $0.kind == .launch } }), let stale = plan.map({ planner.remembered(requires, $0) }), !stale.isEmpty {
              if request.captureEvidence { await evidence(for: &r, state, runDir); hasEvidence = true }
              let names = data.mask(stale.map(\.raw).joined(separator: ", "))
              log("warn", "\(names) was true earlier, but the first step failed: making it true again")
              for p in stale { PrerequisiteSession.shared.invalidate(p, in: sessionKey) }
              let (done, why) = await planner.execute(requires)
              if why == nil {
                plan = mask(done, data)
                events.emit(.plan(plan!))
                warnings.append("the app had forgotten \(names) after a restart, so it was made true again; a probe for it would tell sooner")
                state.usedKeys = []; exec = executor(); hasEvidence = false
                do {
                  try Task.checkCancellation()
                  try await exec.run()
                  r.status = .passed; r.deviation = .none; r.message = exec.message.map(data.mask); r.screenshotPath = nil; r.treePath = nil
                } catch {
                  var f = error as? StepFailure ?? .infrastructure("\(error)")
                  if Task.isCancelled, f.status == .error { f = .infrastructure("stopped by user") }
                  r.status = f.status; r.deviation = f.deviation; r.message = data.mask(f.message)
                }
              } else { log("warn", "\(names) could not be made true again: \(data.mask(why!.message))") }
            }
          }
          Self.note(exec.interruptions, in: &r)
          Self.note(leftover.closed, in: &r, "left open by an earlier run: ")
          leftover.closed = []
          if exec.asserted { assertions += 1 }
          // Every step worked, but none of them said what should be true. That proves nothing, so it is no pass.
          if r.status == .passed, steps.count == sc.steps.count - 1, assertions == 0, !PlaybookValidator.isActionOnly(sc, in: playbook) {
            r.status = .error; r.deviation = .infrastructure; isPlaybookFault = true
            r.message = "every step ran, but the scenario checked nothing: add a Then step with an expected outcome, or tag it @\(PlaybookValidator.actionOnlyTag)"
          }
          r.lane = exec.lane; r.resolvedBy = exec.resolvedBy.map(data.mask); r.actions = exec.actions
          r.outcomes = exec.outcomes.map { var o = $0; o.channel = data.mask(o.channel); o.error = o.error.map(data.mask); return o }
          r.models = exec.models.map { var m = $0; m.provider = data.mask(m.provider); return m }; r.settleMs = exec.settleMs
          r.durationMs = Clock.monoMs() - s0
          if exec.memoryHit { memoryHits += 1 }
          if request.captureEvidence, !hasEvidence, r.deviation != .infrastructure || launchFailure == nil || leftover.open != nil { await evidence(for: &r, state, runDir) }
          // The last step of the run that does anything: a prompt that is open now would meet the next run.
          let isLast = number == scenarios.count - 1 && (steps.count == sc.steps.count - 1 || r.status != .passed)
          if isLast, launchFailure == nil, r.status != .error || isPlaybookFault, !Task.isCancelled {
            let late = await state.clearSystemPrompts(waitMs: exec.outcomes.isEmpty ? 0 : timing.latePromptMs, limit: 3 - exec.interruptions.count)
            Self.note(late.closed, in: &r, "after the last step: ")
            if let open = late.open.map(data.mask) {
              if r.status == .passed {
                r.status = .error; r.deviation = .infrastructure
                r.message = "the step itself passed, but a system prompt is open after the last step: \(open)"
                if request.captureEvidence { await evidence(for: &r, state, runDir) }
              } else { log("warn", "a system prompt is still open after the run and will be in the way of the next one: \(open)") }
            }
          }
          if r.status == .passed || r.status == .failed { r.change = exec.change }
          if r.status == .passed, exec.pendingReview { r.pendingReview = true }
          if let d = exec.draft, r.status != .error {
            // Before and after: the screen the step found, which is the one the step before left, and the one it ended on.
            let found = r.status == .passed ? steps.last(where: { $0.screenshotPath != nil })?.screenshotPath : nil
            suggested.append(Proposal(id: d.id, createdAt: Date(), runId: runId, playbookPath: data.mask(playbook.path), playbookId: safeID, scenario: data.displayText(sc.name),
                                      stepIndex: index, stepText: display, kind: d.kind, summary: data.mask(d.summary), before: d.before.map(data.mask), after: d.after.map(data.mask),
                                      memoryKey: d.memoryKey, playbookEdit: d.playbookEdit, evidence: [found, r.screenshotPath, r.treePath].compactMap { $0 }))
          }
          if request.recordMemory, r.status == .passed { await record(r, state, runDir) }
          if r.status != .passed { status = r.status; fatal = r.status == .error && !isPlaybookFault }
          history.append(display)
        }
        steps.append(r)
        events.emit(.stepFinished(r))
      }
      if fatal, steps.allSatisfy({ $0.status == .skipped }) { status = .skipped }
      if blocked != nil, status == .passed { status = .skipped }
      if status != .passed { needsLaunch = true }      // never let a failed scenario's leftovers fail the next one
      if status != .skipped, request.recordMemory { settleMemory(state, passed: status == .passed, log) }
      for var p in suggested {
        if status != .passed { p.summary += steps[p.stepIndex - steps[0].index].status == .passed ? ". The scenario failed at a later step" : ". The step failed" }
        proposals.append(p)
        guard request.recordMemory else { continue }
        do { try state.proposals?.add(p); if status == .passed { try state.memory?.prove([p.id]) } } catch { log("warn", "could not store proposal \(p.id): \(error)") }
      }
      results.append(ScenarioResult(name: data.displayText(sc.name), tags: sc.tags.map(data.mask), status: status, steps: steps, durationMs: Clock.monoMs() - st0))
      events.emit(.scenarioFinished(name: data.displayText(sc.name), status: status))
    }

    // Teardown always runs: after a pass, a fail or a block. An entry whose `when` value is empty is skipped.
    var teardownCalls: [ToolCallRecord] = []
    for inv in playbook.meta.teardown ?? [] {
      if let w = inv.when, !caller.scope.isSet(w) { log("info", "teardown \(inv.tool) skipped: \(w) is empty"); continue }
      let r = await caller.call(inv.tool, inv.args, .teardown)
      teardownCalls.append(r)
      if !r.ok { let w = data.mask("teardown \(r.summary)"); warnings.append(w); log("warn", w) }
    }

    let calls = results.flatMap(\.steps).flatMap(\.models).filter(isModelCall).count
    var overall: Status = results.contains { $0.status == .error } ? .error : results.contains { $0.status == .failed } ? .failed : .passed
    if blocked != nil, overall == .passed { overall = .skipped }
    // The device session: what this playbook made true or false.
    if blocked == nil, !(earlyLaunchFailure != nil) {
      for p in Planner.predicates(playbook.meta.invalidates ?? [], caller.scope) { PrerequisiteSession.shared.invalidate(p, in: sessionKey) }
      if overall == .passed {
        // A fact nobody can probe is only as good as the last test: one that ran without needing it may have ended it.
        if depth == 0 {
          PrerequisiteSession.shared.keep(in: sessionKey) { f in tools.recipes[f.name]?.probe != nil || requires.contains { PrerequisiteSession.same(f, $0) } }
        }
        for p in Planner.predicates(playbook.meta.provides, caller.scope) where ToolScope.unfilled(p.raw).isEmpty { PrerequisiteSession.shared.add(p, in: sessionKey) }
      } else if depth == 0 {
        PrerequisiteSession.shared.keep(in: sessionKey) { tools.recipes[$0.name]?.probe != nil }
      }
    }
    if request.expectZeroModelCalls, calls > 0 {
      overall = .error
      log("error", "expected zero model calls, but \(calls) were made")
    }
    // Passing only in another way than the approved one is not a clean pass until a person has looked.
    let pending = results.flatMap(\.steps).filter { $0.pendingReview == true }.count
    if pending > 0 {
      let note = "needs review: \(pending) \(pending == 1 ? "step" : "steps") worked only in another way than the approved one"
      warnings.append(note); log("warn", note)
    }
    for w in Factory.deviceWarnings() { warnings.append(w); log("warn", w) }
    if request.recordMemory { do { try appMap.save() } catch { log("warn", "could not write the App Map: \(error)") } }
    var result = RunResult(
      runId: runId, tool: "\(Brand.productName) \(Brand.version)", playbookPath: data.mask(playbook.path), playbookId: safeID,
      featureName: data.displayText(playbook.featureName), device: info, modelPolicy: request.policy.rawValue, startedAt: started,
      durationMs: Clock.monoMs() - t0, status: overall, scenarios: results, modelCalls: calls, memoryHits: memoryHits,
      environment: ["appId": data.mask(appId), "lanes": data.mask(lanes.summary), "memoryRead": "\(request.useMemory)", "memoryWrite": "\(request.recordMemory)",
                    "expectZeroModelCalls": "\(request.expectZeroModelCalls)", "host": ProcessInfo.processInfo.operatingSystemVersionString],
      warnings: warnings.isEmpty ? nil : warnings.map(data.mask))
    if !proposals.isEmpty { result.proposals = proposals }
    result.plan = plan
    result.blocked = blocked
    if !setupCalls.isEmpty { result.setupCalls = setupCalls }
    if !teardownCalls.isEmpty { result.teardownCalls = teardownCalls }
    if depth == 0 { EngineGovernance.finish(&result, workDir: workDir) }
    try EngineJSON.encoder(pretty: true).encode(result).write(to: runDir.appendingPathComponent("result.json"), options: .atomic)
    do { try Factory.writeReports(result, runDir: runDir) } catch { log("error", "could not write reports: \(error)") }
    events.emit(.runFinished(runDir: runDir.path, status: overall))
    return result
  }

  // MARK: Prerequisites, tools and typed checks

  private func mask(_ p: RunPlan, _ data: TemplateData) -> RunPlan {
    RunPlan(items: p.items.map { i in
      var i = i
      i.predicate.raw = data.mask(i.predicate.raw); i.predicate.value = i.predicate.value.map(data.mask)
      i.predicate.args = i.predicate.args.mapValues(data.mask)
      i.detail = data.mask(i.detail); i.error = i.error.map(data.mask)
      return i
    })
  }
  private func mask(_ b: BlockedReason, _ data: TemplateData) -> BlockedReason {
    var b = b
    b.message = data.mask(b.message); b.predicate = b.predicate.map(data.mask)
    return b
  }

  /// A provider playbook runs first, as its own run with its own result, setup and teardown.
  private func runProvider(_ prov: Playbook, request: RunRequest, runDir: URL, appMap: AppMapStore) async -> RunResult? {
    var req = request
    req.playbookPath = prov.path; req.scenarioFilter = nil; req.tagFilter = []; req.data = [:]
    let mem = memory == nil ? nil : DecisionMemory(root: URL(fileURLWithPath: request.memoryRoot), playbookId: prov.meta.id)
    let sub = Runner(device: device, lanes: lanes, memory: mem, sink: nil, secrets: secrets, timing: timing, tools: tools,
                     depth: depth + 1, chain: chain + [prov.meta.id])
    if prov.meta.app[device.info.platform.rawValue] == appMap.snapshot.appId { sub.sharedAppMap = appMap }
    defer { tools.setAuditFile?(runDir.appendingPathComponent("tools.jsonl")) }
    do { return try await sub.run(prov, request: req) } catch {
      sink?.emit(.log(level: "warn", message: "the provider playbook \(prov.meta.id) could not run: \(error)"))
      return nil
    }
  }

  struct TypedStepOutcome {
    var result: StepResult
    var blocked: BlockedReason?
    var warning: String?
    var asserts: Bool
  }

  /// A step ending in `[id]` runs the declared typed check; one ending in `, captured as name` reads a value off the
  /// screen. Anything else returns nil and goes through the lanes as usual.
  private func typedStep(_ step: PlaybookStep, display: String, state: RunState, caller: ToolCaller, index: Int, runDir: URL) async -> TypedStepOutcome? {
    let data = state.data
    var r = StepResult(index: index, keyword: Self.keyword(step.keyword), text: display, line: step.line, status: .passed)
    let s0 = Clock.monoMs()
    if let ref = StepAnnotations.check(in: step.text), let a = state.playbook.meta.assertions?[ref.id] {
      var out = TypedStepOutcome(result: r, asserts: true)
      if let tool = a.tool {
        let check = await TypedCheck.tool(a, tool: tool, caller: caller, timing: timing)
        r.resolvedBy = "tool: \(tool)"
        r.toolCalls = AppTools.isOwn(tool) ? check.calls.map { c in
          // The app's own data: enough of it to understand the verdict, no more.
          var c = c; c.argumentsJSON = data.mask(c.argumentsJSON); c.error = c.error.map(data.mask)
          c.resultJSON = c.resultJSON.map(data.mask).flatMap { $0.count > 1000 ? nil : $0 }
          return c
        } : check.calls
        switch check.verdict {
        case .met:
          r.message = data.mask("\(tool) confirms [\(ref.id)]" + (check.calls.count > 1 ? " after \(check.calls.count) calls" : ""))
        case let .unmet(why):
          r.status = .failed; r.deviation = .assertionFailed; r.message = data.mask("[\(ref.id)] \(why)")
          r.change = ChangeClassification(kind: .regression, confidence: 1, reason: data.mask(why), classifier: "rule: typed check")
          if a.advisory {
            r.status = .passed; r.deviation = .none; r.change = nil
            out.warning = data.mask("advisory check [\(ref.id)] did not hold: \(why)")
          }
        case let .blocked(kind, why):
          r.status = .skipped; r.deviation = .infrastructure; r.message = data.mask("blocked: [\(ref.id)] \(why)")
          if a.advisory { r.status = .passed; r.deviation = .none; out.warning = data.mask("advisory check [\(ref.id)] could not run: \(why)") }
          else { out.blocked = BlockedReason(kind: kind, message: data.mask("[\(ref.id)] \(why)"), tool: tool) }
        }
      } else if a.judge != nil, (try? await state.snapshot()) != nil, let gone = await state.absenceNow() {
        // Also when the check is only advisory: that the app has gone is not a matter of opinion.
        r.status = gone.status; r.deviation = gone.deviation; r.message = data.mask(gone.message)
        if state.request.captureEvidence { await evidence(for: &r, state, runDir) }
      } else if let claim = a.judge {
        r.lane = .judge
        let (verdict, models, problem) = await TypedCheck.judge(claim, state: state, lanes: lanes)
        r.models = models
        r.resolvedBy = lanes.judge?.name
        switch verdict {
        case let .some(v) where v.passed: r.message = data.mask(v.reason)
        case let .some(v):
          if a.advisory { out.warning = data.mask("advisory check [\(ref.id)] did not hold: \(v.reason)"); r.message = out.warning }
          else { r.status = .failed; r.deviation = .assertionFailed; r.message = data.mask("[\(ref.id)] \(v.reason)") }
        case .none:
          let why = problem ?? "no judge model under policy \(state.request.policy.rawValue)"
          if a.advisory { out.warning = "advisory check [\(ref.id)] skipped: \(why)"; r.message = out.warning }
          else { r.status = .error; r.deviation = .infrastructure; r.message = "[\(ref.id)] \(why)" }
        }
      }
      r.durationMs = Clock.monoMs() - s0
      if state.request.captureEvidence, r.lane == .judge { await evidence(for: &r, state, runDir) }
      out.result = r
      return out
    }
    if let cap = StepAnnotations.capture(in: step.text) {
      do {
        let value = try await TypedCheck.capture(cap, state: state, timing: timing)
        caller.scope.captured[cap.name] = value
        r.resolvedBy = "capture: \(cap.example.map { "like `\($0)`" } ?? "by label")"
        r.message = data.mask("captured \(cap.name) = \(value)")
      } catch {
        let f = error as? StepFailure ?? .infrastructure("\(error)")
        r.status = f.status; r.deviation = f.deviation; r.message = data.mask(f.message)
      }
      r.durationMs = Clock.monoMs() - s0
      if state.request.captureEvidence { await evidence(for: &r, state, runDir) }
      return TypedStepOutcome(result: r, asserts: true)
    }
    return nil
  }

  // MARK: Helpers

  /// Records pop-ups that were closed around a step. `when` says so if it wasn't during the step.
  private static func note(_ closed: [Interruption], in r: inout StepResult, _ when: String = "") {
    guard !closed.isEmpty else { return }
    r.interruptions = (r.interruptions ?? []) + closed
    if r.deviation == .none { r.deviation = .unexpectedScreen }
    let what = when + closed.map { "closed the pop-up \"\($0.title)\" with \"\($0.button)\" (\($0.rule))" }.joined(separator: "; ")
    r.message = [what, r.message].compactMap { $0 }.joined(separator: "; then: ")
  }

  enum ResetPolicy {
    case none, once, perScenario
    /// `extra` values may arrive JSON-encoded, so quotes are ignored.
    init(_ raw: String?) {
      switch raw?.trimmingCharacters(in: CharacterSet(charactersIn: "\" ")) {
      case "perScenario": self = .perScenario
      case "once", "true": self = .once
      default: self = .none
      }
    }
  }

  static func select(_ all: [PlaybookScenario], _ r: RunRequest, playbookTags: [String]) -> [PlaybookScenario] {
    func bare(_ t: String) -> String { t.hasPrefix("@") ? String(t.dropFirst()) : t }
    let wanted = Set(r.tagFilter.map(bare))
    return all.filter { s in
      (r.scenarioFilter.map { s.name.localizedCaseInsensitiveContains($0) } ?? true)
        && (wanted.isEmpty || !wanted.isDisjoint(with: (s.tags + playbookTags).map(bare)))
    }
  }

  static func keyword(_ k: StepKeyword) -> String { k == .star ? "*" : k.rawValue.prefix(1).uppercased() + k.rawValue.dropFirst() }

  static func makeRunDir(root: URL, playbookId: String, at date: Date) throws -> URL {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
    let base = "\(f.string(from: date))-\(safeFileName(playbookId))"
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for n in 1...100 {
      let u = root.appendingPathComponent(n == 1 ? base : "\(base)-\(n)", isDirectory: true)
      do { try FileManager.default.createDirectory(at: u, withIntermediateDirectories: false) } catch CocoaError.fileWriteFileExists { continue }
      return u
    }
    throw UnderstudyError("output", "could not create a run folder in \(root.path)")
  }

  /// Screenshot and tree of the screen the step ended on. Missing evidence is worth a warning, not a failed test.
  private func evidence(for r: inout StepResult, _ state: RunState, _ runDir: URL) async {
    let dir = runDir.appendingPathComponent("steps", isDirectory: true)
    let base = String(format: "%03d", r.index)
    do {
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let shot = try await device.screenshot()
      try shot.png.write(to: dir.appendingPathComponent("\(base).png"))
      r.screenshotPath = "steps/\(base).png"
    } catch { state.log("warn", "no screenshot for step \(r.index): \(error)") }
    do {
      let tree = try await state.currentTree()
      try EngineJSON.encoder(pretty: true).encode(state.data.map(tree, state.data.mask)).write(to: dir.appendingPathComponent("\(base).tree.json"))
      r.treePath = "steps/\(base).tree.json"
    } catch { state.log("warn", "no UI tree for step \(r.index): \(error)") }
    guard r.deviation == .appStopped, let crash = await device.crashReport(state.appId) else { return }
    r.message = [r.message, "It crashed: \(state.data.mask(crash.summary))"].compactMap { $0 }.joined(separator: ". ")
    do {
      try Data(state.data.mask(crash.text).utf8).write(to: dir.appendingPathComponent("\(base).crash.\(crash.fileExtension)"))
      r.crashReportPath = "steps/\(base).crash.\(crash.fileExtension)"
    } catch { state.log("warn", "could not keep the crash report of step \(r.index): \(error)") }
  }

  /// The one place that feeds the App Map: the screen a step ended on and what it did to get there.
  private func record(_ r: StepResult, _ state: RunState, _ runDir: URL) async {
    guard let map = state.appMap, let tree = try? await state.currentTree() else { return }
    map.observe(tree: state.data.map(tree, state.data.mask), screenshotPath: r.screenshotPath.map { runDir.appendingPathComponent($0).path }, after: r.actions, label: r.text)
  }

  /// A model's reading of a step is only trusted once its scenario passed; entries that keep failing are dropped.
  private func settleMemory(_ s: RunState, passed: Bool, _ log: (String, String) -> Void) {
    guard let m = s.memory else { return }
    do {
      try m.settle(used: s.usedKeys, passed: passed, seen: s.seenNow)
      if !passed { for k in s.learnedKeys { try m.invalidate(k) } }
    } catch { log("warn", "could not update decision memory: \(error)") }
  }
}
