// OpenTelemetry trace of a run as OTLP/JSON (https://opentelemetry.io/docs/specs/otlp/#json-protobuf-encoding):
// `resourceSpans` -> `scopeSpans` -> `spans`; ids are lower-case hex strings, times are nanosecond strings.
//
// Shape: one root span per run; a child per scenario; a child per step; tool calls as children of the step.
// The trace id and the step span ids are the ones the engine sent to tool servers in `traceparent`
// (stored on `ToolCallRecord.traceparent`), so a tool server's own spans join this trace under the step.
// Attribute names `test.suite.name`, `test.suite.run.status`, `test.case.name`, `test.case.result.status`
// are from the semantic conventions registry (Development stability, semconv 1.46.0).
//
// Never in an attribute: typed text, tool arguments or results, element labels, screen text, error text.
// Quoted text in step names is replaced by "…" (a step like `I enter "hunter2" into "Password"`
// is where typed values live). Tool records were already redacted by the catalogue, and only their
// names and counts are used here.
import CryptoKit
import Foundation
import UnderstudyCore

enum OTelTrace {
  static let fileName = "trace.otlp.json"

  static func write(_ r: RunResult, runDir: URL) throws {
    try render(r).write(to: runDir.appendingPathComponent(fileName), options: .atomic)
  }

  // MARK: status mapping

  /// `test.suite.run.status` values: success, failure, skipped, aborted, timed_out, in_progress.
  static func suiteStatus(_ s: Status, blocked: Bool = false) -> String {
    switch s {
    case .passed: return "success"
    case .failed: return "failure"
    case .skipped: return "skipped"
    case .error: return "aborted"
    }
  }

  /// `test.case.result.status` knows only `pass` and `fail`. A skipped case has no well-known value, so it
  /// is "skipped" (custom values are allowed); an agent error is a `fail` with `error.type` set.
  static func caseStatus(_ s: Status) -> String {
    switch s {
    case .passed: return "pass"
    case .failed, .error: return "fail"
    case .skipped: return "skipped"
    }
  }

  // MARK: render

  static func render(_ r: RunResult) throws -> Data {
    let spans = build(r)
    let doc: [String: Any] = [
      "resourceSpans": [[
        "resource": ["attributes": attrs([
          ("service.name", "understudy"),
          ("service.version", r.toolNameAndVersion.version ?? Brand.version),
          ("telemetry.sdk.name", "understudy-reportkit"),
          ("telemetry.sdk.language", "swift"),
        ])],
        "scopeSpans": [[
          "scope": ["name": "understudy.reportkit", "version": r.toolNameAndVersion.version ?? Brand.version],
          "spans": spans,
        ]],
      ]],
    ]
    return try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
  }

  /// Ids from `traceparent` ("00-<32 hex>-<16 hex>-<2 hex>").
  static func parse(_ traceparent: String?) -> (trace: String, span: String)? {
    guard let t = traceparent else { return nil }
    let p = t.split(separator: "-").map(String.init)
    guard p.count == 4, p[1].count == 32, p[2].count == 16, isHex(p[1]), isHex(p[2]),
          !p[1].allSatisfy({ $0 == "0" }), !p[2].allSatisfy({ $0 == "0" }) else { return nil }
    return (p[1].lowercased(), p[2].lowercased())
  }

  private static func isHex(_ s: String) -> Bool { s.allSatisfy { $0.isHexDigit } }

  static func traceId(_ r: RunResult) -> String {
    let all = allCalls(r).compactMap { parse($0.traceparent)?.trace }
    return all.first ?? derive("\(r.runId)/trace", bytes: 16)
  }

  private static func allCalls(_ r: RunResult) -> [ToolCallRecord] {
    (r.plan?.items ?? []).flatMap { $0.toolCalls ?? [] } + (r.setupCalls ?? []) + r.allSteps.flatMap { $0.toolCalls ?? [] } + (r.teardownCalls ?? [])
  }

  private final class Ids {
    var used: Set<String> = []
    /// `wanted` when it is free, otherwise a derived id; always unique and never all zeros.
    func take(_ wanted: String?, seed: String) -> String {
      if let w = wanted, !used.contains(w) { used.insert(w); return w }
      var n = 0
      while true {
        let d = OTelTrace.derive("\(seed)#\(n)", bytes: 8)
        if !used.contains(d) { used.insert(d); return d }
        n += 1
      }
    }
  }

  private static func build(_ r: RunResult) -> [[String: Any]] {
    let trace = traceId(r)
    let ids = Ids()
    var spans: [[String: Any]] = []
    let t0 = Int64((r.startedAt.timeIntervalSince1970 * 1000).rounded()) * 1_000_000
    func ns(_ ms: Double) -> Int64 { Int64((ms.isFinite ? max(0, ms) : 0) * 1_000_000) }
    func span(_ id: String, parent: String?, _ name: String, start: Int64, end: Int64, _ a: [(String, Any)], status: Int = 0, message: String? = nil) {
      var s: [String: Any] = [
        "traceId": trace, "spanId": id, "name": name, "kind": 1,
        "startTimeUnixNano": String(start), "endTimeUnixNano": String(max(start, end)),
        "attributes": attrs(a),
      ]
      if let parent { s["parentSpanId"] = parent }
      if status != 0 { var st: [String: Any] = ["code": status]; if let message { st["message"] = message }; s["status"] = st }
      spans.append(s)
    }
    func code(_ s: Status) -> Int { s == .passed ? 1 : s == .skipped ? 0 : 2 }

    let suite = r.featureName.isEmpty ? r.playbookId : r.featureName
    let root = ids.take(nil, seed: "\(r.runId)/root")
    var rootAttrs: [(String, Any)] = [
      ("test.suite.name", suite), ("test.suite.run.status", suiteStatus(r.status)),
      ("understudy.run_id", r.runId), ("understudy.playbook_id", r.playbookId), ("understudy.policy", r.modelPolicy),
      ("understudy.model_calls", r.modelCalls), ("understudy.memory_hits", r.memoryHits),
      ("understudy.platform", r.device.platform.rawValue), ("understudy.scenarios", r.scenarios.count),
    ]
    if let b = r.blocked { rootAttrs.append(("understudy.blocked.kind", b.kind.rawValue)) }
    if r.status == .error { rootAttrs.append(("error.type", "agent_error")) }
    span(root, parent: nil, "run \(suite)", start: t0, end: t0 + ns(r.durationMs), rootAttrs, status: code(r.status))

    // Prerequisites, setup and teardown: not part of a scenario, so they hang off the root. The span id the
    // tool saw is the call's own span.
    func loose(_ calls: [ToolCallRecord], group: String, parent: String) {
      for c in calls { toolSpan(c, parent: parent, reuseSpan: true, group: group) }
    }
    func toolSpan(_ c: ToolCallRecord, parent: String, reuseSpan: Bool, group: String) {
      let start = Int64((c.startedAt.timeIntervalSince1970 * 1000).rounded()) * 1_000_000
      let id = ids.take(reuseSpan ? parse(c.traceparent)?.span : nil, seed: "\(r.runId)/call/\(c.id)")
      var a: [(String, Any)] = [("understudy.tool.name", c.tool), ("understudy.tool.purpose", c.purpose.rawValue),
                                ("understudy.tool.ok", c.ok), ("understudy.tool.attempts", c.attempts),
                                ("understudy.tool.group", group)]
      if !c.ok { a.append(("error.type", "tool_error")) }
      span(id, parent: parent, "tool \(c.tool)", start: start, end: start + ns(c.durationMs), a, status: c.ok ? 1 : 2)
    }
    for (n, item) in (r.plan?.items ?? []).enumerated() where !(item.toolCalls ?? []).isEmpty {
      let g = ids.take(nil, seed: "\(r.runId)/plan/\(n)")
      let calls = item.toolCalls ?? []
      let s = Int64((calls[0].startedAt.timeIntervalSince1970 * 1000).rounded()) * 1_000_000
      span(g, parent: root, "prerequisite \(item.predicate.raw)", start: s, end: s + ns(item.durationMs ?? calls.reduce(0) { $0 + $1.durationMs }),
           [("understudy.prerequisite.strategy", item.strategy.rawValue), ("understudy.prerequisite.satisfied", item.satisfied ?? false)],
           status: item.satisfied == false ? 2 : 1)
      loose(calls, group: "plan", parent: g)
    }
    loose(r.setupCalls ?? [], group: "setup", parent: root)

    var clock = t0
    for (si, sc) in r.scenarios.enumerated() {
      let sid = ids.take(nil, seed: "\(r.runId)/scenario/\(si)")
      let sStart = clock
      var caseAttrs: [(String, Any)] = [
        ("test.case.name", sc.name), ("test.suite.name", suite), ("test.case.result.status", caseStatus(sc.status)),
        ("understudy.model_calls", modelCalls(in: sc.steps)), ("understudy.memory_hit", sc.steps.contains { $0.lane == .memory }),
      ]
      if sc.status == .error { caseAttrs.append(("error.type", "agent_error")) }
      if let lane = laneCounts(sc.steps).max(by: { $0.count < $1.count }) { caseAttrs.append(("understudy.lane", lane.lane.rawValue)) }
      var stepClock = sStart
      for step in sc.steps {
        let callSpans = (step.toolCalls ?? []).compactMap { parse($0.traceparent)?.span }
        let stepId = ids.take(callSpans.first, seed: "\(r.runId)/step/\(si)/\(step.index)")
        let end = stepClock + ns(step.durationMs)
        var a: [(String, Any)] = [
          ("understudy.step.index", step.index), ("understudy.step.keyword", step.keyword), ("test.case.name", sc.name),
          ("test.case.result.status", caseStatus(step.status)),
          ("understudy.memory_hit", step.lane == .memory),
        ]
        if let lane = step.lane { a.append(("understudy.lane", lane.rawValue)) }
        if let by = step.resolvedBy, let kind = by.split(separator: ":").first { a.append(("understudy.resolved_by", String(kind))) }
        let used = step.models.filter { $0.lane != .memory && $0.lane != .heuristic }
        if let m = used.first {
          a.append(("understudy.model.name", m.provider))
          a.append(("understudy.model.latency_ms", used.reduce(0) { $0 + $1.latencyMs }))
          if used.contains(where: { $0.promptTokens != nil }) { a.append(("understudy.model.tokens.prompt", used.reduce(0) { $0 + ($1.promptTokens ?? 0) })) }
          if used.contains(where: { $0.outputTokens != nil }) { a.append(("understudy.model.tokens.output", used.reduce(0) { $0 + ($1.outputTokens ?? 0) })) }
        }
        if let settle = step.settleMs { a.append(("understudy.settle_ms", settle)) }
        if step.deviation != .none { a.append(("understudy.deviation", step.deviation.rawValue)) }
        if step.pendingReview == true { a.append(("understudy.pending_review", true)) }
        if step.status == .error { a.append(("error.type", "agent_error")) }
        span(stepId, parent: sid, maskedName(step), start: stepClock, end: end, a, status: code(step.status),
             message: step.status == .failed || step.status == .error ? step.deviation.rawValue : nil)
        for c in step.toolCalls ?? [] { toolSpan(c, parent: stepId, reuseSpan: false, group: "step") }
        stepClock = end
      }
      let sEnd = max(stepClock, sStart + ns(sc.durationMs))
      span(sid, parent: root, "scenario \(sc.name)", start: sStart, end: sEnd, caseAttrs, status: code(sc.status),
           message: sc.status == .failed || sc.status == .error ? (failingStep(sc)?.deviation.rawValue) : nil)
      clock = sEnd
    }
    loose(r.teardownCalls ?? [], group: "teardown", parent: root)
    return spans
  }

  // MARK: helpers

  /// Step span name: keyword and text, with anything quoted replaced.
  static func maskedName(_ s: StepResult) -> String { "\(s.keyword) \(maskQuoted(s.text))" }

  static func maskQuoted(_ text: String) -> String {
    var out = "", closing: Character?
    let pairs: [Character: Character] = ["\"": "\"", "“": "”", "'": "'", "‘": "’", "`": "`"]
    for ch in text {
      if let c = closing { if ch == c { closing = nil; out.append("…"); out.append(ch) } }
      else if let c = pairs[ch] { closing = c; out.append(ch) }
      else { out.append(ch) }
    }
    if closing != nil { out.append("…") }       // an opening quote with no end: hide the rest
    return out
  }

  /// OTLP/JSON AnyValue: ints are strings (64-bit), the rest as usual.
  static func attrs(_ list: [(String, Any)]) -> [[String: Any]] {
    list.map { key, v in
      let value: [String: Any]
      switch v {
      case let b as Bool: value = ["boolValue": b]
      case let i as Int: value = ["intValue": String(i)]
      case let d as Double: value = d.isFinite ? ["doubleValue": d] : ["stringValue": "0"]
      default: value = ["stringValue": "\(v)"]
      }
      return ["key": key, "value": value]
    }
  }

  static func derive(_ seed: String, bytes: Int) -> String {
    var h = Array(SHA256.hash(data: Data(seed.utf8)).prefix(bytes))
    if h.allSatisfy({ $0 == 0 }) { h[0] = 1 }
    return h.map { String(format: "%02x", $0) }.joined()
  }
}
