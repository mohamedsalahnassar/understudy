// Common Test Report Format, https://ctrf.io. Field names follow the published JSON schema, which
// rejects unknown keys everywhere except inside `extra`.
import Foundation
import UnderstudyCore

enum CTRFReport {
  static func render(_ r: RunResult) throws -> Data {
    let start = Int((r.startedAt.timeIntervalSince1970 * 1000).rounded())
    let duration = milliseconds(r.durationMs)

    var tests = r.scenarios.map { test($0, in: r) }
    if (r.status == .failed || r.status == .error) && !r.scenarios.contains(where: { $0.status == .failed || $0.status == .error }) {
      tests.append([
        "name": "run", "status": "failed", "rawStatus": r.status.rawValue, "duration": duration,
        "message": "The run ended with status \(r.status.rawValue) without a failing scenario",
      ])
    }
    func count(_ status: String) -> Int { tests.filter { $0["status"] as? String == status }.count }

    let tool = r.toolNameAndVersion
    var toolInfo: [String: Any] = ["name": tool.name]
    if let version = tool.version { toolInfo["version"] = version }

    var environment: [String: Any] = [
      "osPlatform": r.device.platform.rawValue,
      "osVersion": r.device.osVersion,
      "testEnvironment": r.device.name,
    ]
    let env = r.reportableEnvironment
    if !env.isEmpty {
      environment["extra"] = Dictionary(uniqueKeysWithValues: env.map { ($0.key, $0.value) })
    }

    var extra: [String: Any] = [
      "runId": r.runId,
      "playbookId": r.playbookId,
      "modelPolicy": r.modelPolicy,
      "modelCalls": r.modelCalls,
      "memoryHits": r.memoryHits,
      "lanes": lanes(r.allSteps),
      "device": ["id": r.device.id, "name": r.device.name],
    ]
    if let w = r.warnings, !w.isEmpty { extra["warnings"] = w }
    if let b = r.blocked { extra["blocked"] = blocked(b) }
    if let p = r.plan, !p.items.isEmpty { extra["plan"] = p.items.map(planLine) }
    if let t = r.setupCalls, !t.isEmpty { extra["setup"] = t.map(toolCall) }
    if let t = r.teardownCalls, !t.isEmpty { extra["teardown"] = t.map(toolCall) }

    let report: [String: Any] = [
      "reportFormat": "CTRF",
      "specVersion": "1.0.0",
      "timestamp": iso8601(r.startedAt),
      "generatedBy": tool.name,
      "results": [
        "tool": toolInfo,
        "summary": [
          "tests": tests.count,
          "passed": count("passed"),
          "failed": count("failed"),
          "skipped": count("skipped"),
          "pending": 0,
          "other": 0,
          "start": start,
          "stop": start + duration,
          "duration": duration,
        ],
        "tests": tests,
        "environment": environment,
        "extra": extra,
      ] as [String: Any],
    ]
    return try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
  }

  private static func test(_ s: ScenarioResult, in r: RunResult) -> [String: Any] {
    var t: [String: Any] = [
      "name": s.name,
      // "error" is reported as failed so a CI gate on `summary.failed` can't miss it.
      "status": s.status == .error ? "failed" : s.status.rawValue,
      "rawStatus": s.status.rawValue,
      "duration": milliseconds(s.durationMs),
      "filePath": r.playbookPath,
      "suite": [r.featureName.isEmpty ? r.playbookId : r.featureName],
      "steps": s.steps.map { step -> [String: Any] in
        var extra: [String: Any] = ["durationMs": milliseconds(step.durationMs)]
        if let lane = step.lane { extra["lane"] = lane.rawValue }
        if let by = step.resolvedBy { extra["resolvedBy"] = by }
        if let settle = step.settleMs { extra["settleMs"] = milliseconds(settle) }
        if let path = step.screenshotPath { extra["screenshot"] = path }
        if let calls = step.toolCalls, !calls.isEmpty { extra["toolCalls"] = calls.map(toolCall) }
        return [
          "name": "\(step.keyword) \(step.text)",
          "status": step.status == .error ? "failed" : step.status.rawValue,
          "extra": extra,
        ]
      },
    ]
    if !s.tags.isEmpty { t["tags"] = s.tags }
    var extra: [String: Any] = ["lanes": lanes(s.steps), "modelCalls": modelCalls(in: s.steps)]
    if s.status == .skipped, let b = r.blocked { t["message"] = "blocked: \(b.message)"; extra["blocked"] = blocked(b) }
    if let step = failingStep(s) {
      t["message"] = failureMessage(step)
      t["trace"] = stepLog(s)
      if step.line > 0 { t["line"] = step.line }
      if let path = step.screenshotPath { t["screenshot"] = path }
      extra["deviation"] = step.deviation.rawValue
    }
    t["extra"] = extra
    return t
  }

  private static func blocked(_ b: BlockedReason) -> [String: Any] {
    var d: [String: Any] = ["kind": b.kind.rawValue, "message": b.message]
    if let p = b.predicate { d["predicate"] = p }
    if let t = b.tool { d["tool"] = t }
    return d
  }

  /// Already redacted by the catalogue.
  private static func toolCall(_ c: ToolCallRecord) -> [String: Any] {
    var d: [String: Any] = ["tool": c.tool, "purpose": c.purpose.rawValue, "ok": c.ok, "arguments": c.argumentsJSON,
                            "attempts": c.attempts, "durationMs": milliseconds(c.durationMs)]
    if let x = c.resultJSON { d["result"] = x }
    if let x = c.error { d["error"] = x }
    if let x = c.policy { d["policy"] = x }
    return d
  }

  private static func lanes(_ steps: [StepResult]) -> [String: Int] {
    Dictionary(uniqueKeysWithValues: laneCounts(steps).map { ($0.lane.rawValue, $0.count) })
  }

  private static func milliseconds(_ ms: Double) -> Int {
    ms.isFinite ? max(0, Int(ms.rounded())) : 0
  }
}
