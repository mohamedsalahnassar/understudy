// The prerequisite planner, setup/teardown and typed checks' tool calls.
//
// Before the first step, each `requires` predicate is settled in a fixed order: (a) cached truth in this device session,
// (b) the recipe's read-only probe, (c) the recipe's tool fast path, (d) a provider playbook of the same suite whose
// `provides` matches, (e) an App Map route for `screen == X`. Whatever cannot be settled blocks the run.
import Foundation
import PlaybookKit
import ToolKit
import UnderstudyCore

/// Calls catalogue tools with placeholders filled, and keeps every record. One per run.
final class ToolCaller: @unchecked Sendable {
  let catalog: ToolCatalog?
  let problem: String?
  var scope: ToolScope
  private var specs: [String: ToolSpec]?
  private let log: (String, String) -> Void
  /// The engine's own tools (`app.…`). Set once the run knows its device.
  var own: ((String, [String: String]) async throws -> [String: Any])?

  init(access: ToolAccess, scope: ToolScope, log: @escaping (String, String) -> Void) {
    catalog = access.catalog; problem = access.problem; self.scope = scope; self.log = log
  }

  func knownTools() async -> Set<String>? {
    guard let catalog else { return nil }
    if specs == nil { specs = (try? await catalog.tools()).map { Dictionary($0.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a }) } }
    return specs.map { Set($0.keys).union(AppTools.all.map(\.name)) }
  }

  /// `args` still hold placeholders; they are filled from `scope` here. A placeholder that stays empty refuses the call.
  func call(_ tool: String, _ args: [String: String], _ purpose: ToolCallPurpose) async -> ToolCallRecord {
    let filled = scope.fill(args)
    let started = Date(), t0 = Clock.monoMs()
    let missing = filled.values.flatMap(ToolScope.unfilled)
    guard missing.isEmpty else {
      let json = ToolJSON.arguments(filled, schema: nil)
      return ToolCallRecord(id: UUID().uuidString, tool: tool, purpose: purpose, argumentsJSON: json, ok: false,
                            error: "nothing to fill \(missing.joined(separator: ", ")) with", startedAt: started, durationMs: 0)
    }
    if AppTools.isOwn(tool), let own {
      var r = ToolCallRecord(id: UUID().uuidString, tool: tool, purpose: purpose, argumentsJSON: ToolJSON.arguments(filled, schema: nil), ok: false,
                             policy: "allowed: read-only", startedAt: started, durationMs: 0)
      do { r.resultJSON = ToolJSON.text(try await own(tool, filled)); r.ok = true } catch { r.error = "environment: \((error as? UnderstudyError)?.message ?? "\(error)")" }
      r.durationMs = Clock.monoMs() - t0
      return r
    }
    guard let catalog else {
      return ToolCallRecord(id: UUID().uuidString, tool: tool, purpose: purpose, argumentsJSON: ToolJSON.arguments(filled, schema: nil), ok: false,
                            error: "environment: no tool catalogue: \(problem ?? "none configured")", startedAt: started, durationMs: Clock.monoMs() - t0)
    }
    _ = await knownTools()
    let json = ToolJSON.arguments(filled, schema: specs?[tool]?.inputSchemaJSON)
    // One span per step: a typed check's retries share the step's span; other calls get one each.
    let span = ToolTrace.traceparent ?? Trace.stepParent()
    let r = await ToolTrace.$traceparent.withValue(span) { await catalog.call(tool, argumentsJSON: json, purpose: purpose) }
    log("debug", "tool \(r.summary)")
    return r
  }
}

/// Settles `requires` before the first step.
final class Planner {
  struct Context {
    var state: RunState
    var access: ToolAccess
    var tools: ToolCaller
    var sessionKey: String
    var depth: Int
    var chain: [String]               // playbook ids being planned, to refuse cycles
    /// Runs a provider playbook as its own run; nil when it could not start at all.
    var runProvider: (Playbook) async -> RunResult?
    /// Facts declared true by `--assume`: recorded as cached, never probed or satisfied.
    var assumed: [Predicate] = []
  }
  private let c: Context
  private var providerCache: [Playbook]?
  init(_ c: Context) { self.c = c }

  private var log: (String, String) -> Void { c.state.log }

  /// The predicates, filled and parsed. A predicate that doesn't parse is a playbook mistake the validator reports.
  static func predicates(_ raws: [String], _ scope: ToolScope) -> [Predicate] {
    raws.compactMap { try? PredicateParser.parse(scope.fill($0)) }
  }

  /// What the planner intends to try, without calling anything: shown before the run.
  func preview(_ preds: [Predicate]) -> RunPlan {
    RunPlan(items: preds.map { p in
      if isAssumed(p) { return Self.assumedItem(p) }
      if PrerequisiteSession.shared.holds(p, in: c.sessionKey) { return PlanItem(predicate: p, strategy: .cached, detail: "true earlier in this device session") }
      if let r = c.access.recipes[p.name] {
        if let probe = r.probe, let tool = probe.tool, r.satisfy.isEmpty { return PlanItem(predicate: p, strategy: .probe, detail: "check with \(tool)") }
        if !r.satisfy.isEmpty { return PlanItem(predicate: p, strategy: .tool, detail: describe(r, p)) }
      }
      if let prov = providers(for: p).first { return PlanItem(predicate: p, strategy: .playbook, detail: "playbook \(prov.meta.id)") }
      if p.name == "screen", let v = p.value { return PlanItem(predicate: p, strategy: .appMap, detail: "route to \(v)") }
      return PlanItem(predicate: p, strategy: .unmet, detail: why(p))
    })
  }

  /// Settles each predicate in order; stops at the first that can't be met.
  func execute(_ preds: [Predicate]) async -> (RunPlan, BlockedReason?) {
    var items: [PlanItem] = []
    for (n, p) in preds.enumerated() {
      let t0 = Clock.monoMs()
      var item = await settle(p)
      item.durationMs = Clock.monoMs() - t0
      items.append(item)
      if item.satisfied == true { PrerequisiteSession.shared.add(p, in: c.sessionKey); continue }
      // The rest were never tried: they stay in the plan as they were intended.
      items += preview(Array(preds[(n + 1)...])).items.map { var i = $0; i.detail = "not tried: \(i.detail)"; return i }
      let env = item.toolCalls?.last?.isEnvironmentError == true || (item.error ?? "").lowercased().hasPrefix("environment:")
      let policy = item.toolCalls?.last?.isPolicyDenial == true
      let reason = BlockedReason(kind: env ? .environment : policy ? .policy : .prerequisite,
                                 message: "prerequisite \(p.raw) is not met: \(item.error ?? item.detail)", predicate: p.raw,
                                 tool: item.toolCalls?.last?.tool)
      return (RunPlan(items: items), reason)
    }
    return (RunPlan(items: items), nil)
  }

  // MARK: One predicate

  /// Those of `preds` that were only remembered: nobody asked the app or its server, and nobody vouched for them.
  func remembered(_ preds: [Predicate], _ plan: RunPlan) -> [Predicate] {
    preds.filter { p in
      !isAssumed(p) && c.access.recipes[p.name]?.probe == nil && plan.items.contains { $0.predicate.raw == p.raw && $0.strategy == .cached }
    }
  }

  /// `--assume name`, `--assume name(role=x)` or `--assume name == v` covers a predicate with that name whose arguments and value agree with what was assumed.
  func isAssumed(_ p: Predicate) -> Bool {
    c.assumed.contains { a in
      a.name == p.name && a.args.allSatisfy { p.args[$0.key] == $0.value } && (a.op == nil || (a.op == p.op && a.value == p.value))
    }
  }
  static func assumedItem(_ p: Predicate) -> PlanItem {
    PlanItem(predicate: p, strategy: .cached, detail: "assumed by --assume", satisfied: true)
  }

  private func settle(_ p: Predicate) async -> PlanItem {
    if isAssumed(p) { return Self.assumedItem(p) }
    var calls: [ToolCallRecord] = []
    var errors: [String] = []
    let recipe = c.access.recipes[p.name]
    // (a) cached. A fact with a probe is confirmed by it: an app relaunched since may have forgotten a login.
    if PrerequisiteSession.shared.holds(p, in: c.sessionKey) {
      guard let probe = recipe?.probe else {
        return PlanItem(predicate: p, strategy: .cached, detail: "true earlier in this device session", satisfied: true)
      }
      let (ok, recs, _) = await run(probe, for: p, purpose: .probe)
      if ok { return PlanItem(predicate: p, strategy: .cached, detail: "true earlier in this device session; \(probe.tool!) agrees", satisfied: true, toolCalls: recs) }
      PrerequisiteSession.shared.invalidate(Predicate(raw: p.raw, name: p.name), in: c.sessionKey)
      errors.append("cached, but \(probe.tool!) no longer agrees")
      calls += recs
      // Settle it afresh below; the probe has just answered, so it is not asked again.
      return await settleAfresh(p, recipe: recipe, calls: calls, errors: errors, skipProbe: true)
    }
    return await settleAfresh(p, recipe: recipe, calls: calls, errors: errors, skipProbe: false)
  }

  private func settleAfresh(_ p: Predicate, recipe: PrerequisiteRecipe?, calls: [ToolCallRecord], errors: [String], skipProbe: Bool) async -> PlanItem {
    var calls = calls, errors = errors
    // (b) probe
    if skipProbe {
    } else if let probe = recipe?.probe {
      let (ok, recs, why) = await run(probe, for: p, purpose: .probe)
      calls += recs
      if ok { return PlanItem(predicate: p, strategy: .probe, detail: "\(probe.tool!) says it holds", satisfied: true, toolCalls: calls) }
      if let why { errors.append("probe: \(why)") }
    } else if p.name == "screen", let target = p.value, await onScreen(target) {
      return PlanItem(predicate: p, strategy: .probe, detail: "already on \(target)", satisfied: true)
    }
    // (c) tool fast path
    if let recipe, !recipe.satisfy.isEmpty {
      var done = true
      for step in recipe.satisfy {
        let (ok, recs, why) = await run(step, for: p, purpose: .prerequisite)
        calls += recs
        if !ok { done = false; errors.append("tool fast path: \(why ?? "failed")"); break }
      }
      if done, let probe = recipe.probe {
        // The app may take a moment to act on a deep link before the backend sees it.
        let until = Clock.monoMs() + 3000
        var lastWhy: String?
        while true {
          let (ok, recs, why) = await run(probe, for: p, purpose: .probe)
          calls += recs
          if ok { lastWhy = nil; break }
          lastWhy = why ?? ""
          if recs.last?.isEnvironmentError == true || Clock.monoMs() + 500 > until { break }
          try? await Task.sleep(nanoseconds: 500_000_000)
        }
        if let w = lastWhy { done = false; errors.append("tool fast path ran, but the probe still says no: \(w)") }
      }
      if done {
        return PlanItem(predicate: p, strategy: .tool, detail: describe(recipe, p), satisfied: true, toolCalls: calls)
      }
      // An environment that is down stays down: a provider playbook would only fail later for the same reason.
      if calls.last?.isEnvironmentError == true || calls.last?.isPolicyDenial == true {
        return PlanItem(predicate: p, strategy: .tool, detail: describe(recipe, p), satisfied: false, toolCalls: calls, error: errors.last)
      }
    }
    // (d) provider playbook
    for prov in providers(for: p) {
      guard !c.chain.contains(prov.meta.id), c.depth < 3 else { errors.append("playbook \(prov.meta.id) would run in a loop"); continue }
      log("info", "running \(prov.meta.id) first: it provides \(p.raw)")
      guard let r = await c.runProvider(prov) else {
        errors.append("playbook \(prov.meta.id) could not start")
        continue
      }
      let detail = "playbook \(prov.meta.id) (run \(r.runId): \(r.blocked != nil ? "blocked" : r.status.rawValue))"
      if r.status == .passed {
        return PlanItem(predicate: p, strategy: .playbook, detail: detail, satisfied: true, toolCalls: calls.isEmpty ? nil : calls)
      }
      // A provider that failed makes its dependents blocked, not failed.
      return PlanItem(predicate: p, strategy: .playbook, detail: detail, satisfied: false, toolCalls: calls.isEmpty ? nil : calls,
                      error: "the provider playbook \(prov.meta.id) did not pass (\(r.blocked?.message ?? r.status.rawValue))")
    }
    // (e) App Map route
    if p.name == "screen", let target = p.value {
      switch await route(to: target) {
      case .success(let how): return PlanItem(predicate: p, strategy: .appMap, detail: how, satisfied: true)
      case .failure(let e): errors.append(e.message)
      }
    }
    let strategy: PrerequisiteStrategy = calls.isEmpty ? .unmet : recipe?.satisfy.isEmpty == false ? .tool : .probe
    return PlanItem(predicate: p, strategy: strategy, detail: errors.isEmpty ? why(p) : errors.joined(separator: "; "),
                    satisfied: false, toolCalls: calls.isEmpty ? nil : calls, error: errors.last ?? why(p))
  }

  private func why(_ p: Predicate) -> String {
    var s = "no recipe in .suite/prerequisites.yaml, no playbook in the suite provides it"
    if p.name == "screen" { s += ", and the App Map knows no way there" }
    if let rp = c.access.recipeProblem { s += " (\(rp))" }
    return s
  }

  private func describe(_ r: PrerequisiteRecipe, _ p: Predicate) -> String {
    let scope = recipeScope(p)
    return r.satisfy.map { s in
      if let u = s.openURL { return "open \(c.state.data.mask(scope.fill(u)))" }
      let args = scope.fill(s.args).sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
      return c.state.data.mask("\(s.tool!)(\(args))") + (s.repeatCount.map { " ×\(scope.fill($0))" } ?? "")
    }.joined(separator: " → ")
  }

  private func recipeScope(_ p: Predicate) -> ToolScope {
    var s = c.tools.scope
    s.args = p.args; s.value = p.value
    return s
  }

  /// One recipe entry. Captures go to `captured.*` for the rest of the run.
  private func run(_ step: RecipeStep, for p: Predicate, purpose: ToolCallPurpose) async -> (Bool, [ToolCallRecord], String?) {
    var scope = recipeScope(p)
    if let u = step.openURL {
      let url = scope.fill(u)
      if let left = ToolScope.unfilled(url).first { return (false, [], "nothing to fill \(left) with in \(c.state.data.mask(url))") }
      do {
        try await c.state.device.openURL(url)
        c.state.tree = nil; c.state.launchIsFresh = false
        _ = await c.state.settle()
        // iOS asks "Open in <app>?" for a custom scheme; it is answered as the playbook's `interruptions` say.
        let (_, open) = await c.state.clearSystemPrompts(waitMs: 1000)
        if let open { return (false, [], "the deep link left a system prompt open: \(open)") }
        return (true, [], nil)
      } catch { return (false, [], "could not open \(c.state.data.mask(url)): \(error)") }
    }
    let times = step.repeatCount.map { Int(scope.fill($0).trimmingCharacters(in: .whitespaces)) ?? -1 } ?? 1
    guard times >= 0 else { return (false, [], "`repeat` is not a number: \(step.repeatCount!)") }
    var recs: [ToolCallRecord] = []
    for _ in 0..<times {
      scope = recipeScope(p)   // with the latest captures
      let r = await withToolScope(scope) { await c.tools.call(step.tool!, step.args, purpose) }
      recs.append(r)
      guard r.ok else { return (false, recs, r.isPolicyDenial ? r.policy : r.error ?? "the call failed") }
      let valuePaths = Set(step.expect.filter { $0.value.contains("{{value}}") }.keys)
      let wrong = ToolJSON.mismatches(scope.fill(step.expect), in: r.resultJSON, op: p.op, opPaths: valuePaths)
      if !wrong.isEmpty { return (false, recs, wrong.joined(separator: "; ")) }
      for (name, path) in step.capture {
        guard let v = ToolJSON.capture(path, from: r.resultJSON) else { return (false, recs, "\(path) is not in the answer of \(step.tool!)") }
        c.tools.scope.captured[name] = v
      }
    }
    return (true, recs, nil)
  }

  /// Calls with `args`/`value` of the predicate in scope, leaving the run's scope as it was apart from captures.
  private func withToolScope<T>(_ scope: ToolScope, _ body: () async -> T) async -> T {
    let saved = c.tools.scope
    c.tools.scope = scope
    let r = await body()
    var after = saved
    after.captured = c.tools.scope.captured
    c.tools.scope = after
    return r
  }

  // MARK: Provider playbooks

  func providers(for p: Predicate) -> [Playbook] {
    let platform = c.state.device.info.platform
    return suitePlaybooks().filter { pb in
      pb.meta.id != c.state.playbook.meta.id && pb.meta.app[platform.rawValue] == c.state.appId
        && Self.predicates(pb.meta.provides, ToolScope(data: pb.meta.data)).contains { PrerequisiteSession.same($0, p) }
    }
  }

  private func suitePlaybooks() -> [Playbook] {
    if let p = providerCache { return p }
    var out: [Playbook] = []
    if let root = c.access.suiteRoot,
       let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
      for case let u as URL in e {
        let name = u.lastPathComponent.lowercased()
        if ["vendor", "node_modules", "build"].contains(name) { e.skipDescendants(); continue }
        guard name.hasSuffix(".feature.md") || name.hasSuffix(".feature") else { continue }
        guard u.standardizedFileURL.path != URL(fileURLWithPath: c.state.playbook.path).standardizedFileURL.path,
              let pb = try? PlaybookParser.parse(fileAt: u), PlaybookValidator.validate(pb).isEmpty else { continue }
        out.append(pb)
      }
    }
    providerCache = out.sorted { $0.path < $1.path }
    return providerCache!
  }

  // MARK: Screens

  private func onScreen(_ name: String) async -> Bool {
    guard let map = c.state.appMap, let tree = try? await c.state.snapshot() else { return false }
    let here = map.screenId(for: tree)
    if let target = map.screen(named: name) { return target.id == here }
    return ScreenFacts(tree).name.caseInsensitiveCompare(name) == .orderedSame
  }

  private func route(to name: String) async -> Result<String, UnderstudyError> {
    guard let map = c.state.appMap, let target = map.screen(named: name) else {
      return .failure(UnderstudyError("route", "the App Map has no screen called \(name)"))
    }
    guard var tree = try? await c.state.snapshot() else { return .failure(UnderstudyError("route", "could not read the screen")) }
    guard let edges = map.route(from: map.screenId(for: tree), to: target.id) else {
      return .failure(UnderstudyError("route", "the App Map knows no way from \(ScreenFacts(tree).name) to \(target.name)"))
    }
    for e in edges {
      let a = e.action
      guard a.kind == .tap, let el = tree.elements.first(where: { a.identifier != nil && $0.identifier == a.identifier })
              ?? tree.elements.first(where: { a.label != nil && $0.label == a.label }) else {
        return .failure(UnderstudyError("route", "could not replay \"\(e.label)\" on the way to \(target.name)"))
      }
      do {
        let o = try await c.state.device.perform(.tapElement(ref: el.ref), in: tree)
        guard o.ok else { return .failure(UnderstudyError("route", "\"\(e.label)\" failed: \(o.error ?? "")")) }
      } catch { return .failure(UnderstudyError("route", "\"\(e.label)\" failed: \(error)")) }
      _ = await c.state.settle()
      c.state.launchIsFresh = false
      guard let t = try? await c.state.snapshot() else { return .failure(UnderstudyError("route", "could not read the screen")) }
      tree = t
    }
    guard map.screenId(for: tree) == target.id else {
      return .failure(UnderstudyError("route", "replayed the route, but the app is not on \(target.name)"))
    }
    return .success("route: " + edges.map(\.label).joined(separator: " → ") + " → \(target.name)")
  }
}

extension ToolScope {
  /// Front-matter data and overrides as written, so tool arguments keep `secret://` references for the catalogue.
  static func forRun(_ p: Playbook, request: RunRequest, scenario: PlaybookScenario?) -> ToolScope {
    ToolScope(data: p.meta.data.merging(request.data) { _, o in o }, examples: scenario?.examples ?? [:])
  }
}
