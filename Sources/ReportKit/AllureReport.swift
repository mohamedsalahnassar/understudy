// Allure results (https://allurereport.org/docs/how-it-works-test-result-file/): a folder of
// `<uuid>-result.json` (one per scenario), `<uuid>-container.json` (setup / teardown tool calls),
// `<uuid>-attachment.png|txt` and `environment.properties`. Field names follow the docs page; the
// page publishes no JSON schema, so the tests check keys and types against its property list.
import CryptoKit
import Foundation
import UnderstudyCore

enum AllureReport {
  static let folderName = "allure-results"

  /// Allure statuses are passed, failed, broken, skipped and unknown (https://allurereport.org/docs/test-statuses/).
  /// "broken" is a test that could not check the product: an agent error, or a failure that is the environment's
  /// (infrastructure, a failed injection), not the app's. A real assertion failure stays "failed".
  static func status(_ s: Status, deviation: DeviationKind = .none) -> String {
    switch s {
    case .passed: return "passed"
    case .skipped: return "skipped"
    case .error: return "broken"
    case .failed: return deviation == .infrastructure || deviation == .actionFailed ? "broken" : "failed"
    }
  }

  @discardableResult
  static func write(_ r: RunResult, runDir: URL) throws -> URL {
    let fm = FileManager.default
    let out = runDir.appendingPathComponent(folderName)
    try? fm.removeItem(at: out)      // a re-render replaces the folder: stale uuids would show up as extra tests
    try fm.createDirectory(at: out, withIntermediateDirectories: true)

    var clock = ms(r.startedAt)
    var uuids: [String] = []
    for (i, s) in r.scenarios.enumerated() {
      let uuid = stableUUID("\(r.runId)/scenario/\(i)")
      uuids.append(uuid)
      let result = scenario(s, index: i, uuid: uuid, start: clock, in: r, runDir: runDir, out: out)
      try write(result, to: out.appendingPathComponent("\(uuid)-result.json"))
      clock += Int(s.durationMs.isFinite ? s.durationMs : 0)
    }
    try container(r, children: uuids, out: out)
    try environment(r, out: out)
    return out
  }

  // MARK: scenario

  private static func scenario(_ s: ScenarioResult, index: Int, uuid: String, start: Int, in r: RunResult, runDir: URL, out: URL) -> [String: Any] {
    let (base, row) = outlineParts(s.name)
    let feature = r.featureName.isEmpty ? r.playbookId : r.featureName
    let fullName = "\(r.playbookId): \(feature) > \(base)"
    let failing = failingStep(s)
    let st = failing.map { status(s.status, deviation: $0.deviation) } ?? status(s.status)

    var parameters: [[String: Any]] = []
    if let row { parameters.append(["name": "row", "value": row]) }      // the result keeps the row number, not the example values
    let params = row.map { "row=\($0)" } ?? ""

    var labels: [[String: String]] = [
      ["name": "feature", "value": feature],
      ["name": "suite", "value": r.playbookId],
      ["name": "parentSuite", "value": r.device.platform.rawValue],
      ["name": "framework", "value": Brand.productName],
      ["name": "platform", "value": r.device.platform.rawValue],
      ["name": "device", "value": "\(r.device.name) (\(r.device.osVersion))"],
      ["name": "policy", "value": r.modelPolicy],
    ]
    for t in s.tags { labels.append(["name": "tag", "value": t]) }
    for lane in laneCounts(s.steps) { labels.append(["name": "lane", "value": lane.lane.rawValue]) }
    let steps = s.steps
    if steps.contains(where: { $0.status == .passed && $0.change != nil && $0.change?.kind != .regression }) {
      labels.append(["name": "healed", "value": "true"])
    }
    if steps.contains(where: { $0.pendingReview == true }) { labels.append(["name": "pendingReview", "value": "true"]) }
    let flaky = isFlaky(s)
    if flaky { labels.append(["name": "flaky", "value": "true"]) }

    // Steps run one after the other; the result stores durations, not clock times.
    var t = start
    var allureSteps: [[String: Any]] = []
    for step in steps {
      let d = Int(step.durationMs.isFinite ? max(0, step.durationMs) : 0)
      allureSteps.append(stepJSON(step, start: t, stop: t + d, out: out, runDir: runDir))
      t += d
    }

    var details: [String: Any] = [:]
    if flaky { details["flaky"] = true }
    if s.status == .skipped, let b = r.blocked {
      details["message"] = "blocked (\(b.kind.rawValue)): \(b.message)"
    } else if let f = failing {
      details["message"] = failureMessage(f)
      details["trace"] = stepLog(s)
    }

    var attachments: [[String: Any]] = []
    if failing != nil, let a = attachText(stepLog(s), name: "Step log", uuid: stableUUID("\(uuid)/log"), out: out) { attachments.append(a) }

    var result: [String: Any] = [
      "uuid": uuid,
      "historyId": digest("\(fullName)|\(params)"),
      "testCaseId": digest(fullName),
      "fullName": fullName,
      "name": base,
      "labels": labels,
      "parameters": parameters,
      "status": st,
      "stage": "finished",
      "start": start,
      "stop": start + Int(s.durationMs.isFinite ? s.durationMs : 0),
      "steps": allureSteps,
      "attachments": attachments,
    ]
    if !details.isEmpty { result["statusDetails"] = details }
    if let desc = descriptionText(r) { result["description"] = desc }
    return result
  }

  private static func stepJSON(_ step: StepResult, start: Int, stop: Int, out: URL, runDir: URL) -> [String: Any] {
    var j: [String: Any] = [
      "name": "\(step.keyword) \(step.text)",
      "status": status(step.status, deviation: step.deviation),
      "stage": "finished",
      "start": start, "stop": stop,
    ]
    var details: [String: Any] = [:]
    if let m = step.message { details["message"] = m }
    if step.deviation != .none { details["trace"] = "\(step.deviation.rawValue)" }
    if !details.isEmpty { j["statusDetails"] = details }

    var sub: [[String: Any]] = []
    for i in step.interruptions ?? [] {
      var x: [String: Any] = ["name": "Closed pop-up \"\(i.title)\" with \(i.button)", "status": "passed", "stage": "finished", "start": start, "stop": start]
      if let a = attachScreenshot(i.screenshotPath, name: "Pop-up", out: out, runDir: runDir) { x["attachments"] = [a] }
      sub.append(x)
    }
    for c in step.toolCalls ?? [] { sub.append(toolStep(c)) }
    if !sub.isEmpty { j["steps"] = sub }

    var attachments: [[String: Any]] = []
    if let a = attachScreenshot(step.screenshotPath, name: "Screen after step \(step.index)", out: out, runDir: runDir) { attachments.append(a) }
    if !attachments.isEmpty { j["attachments"] = attachments }

    var params: [[String: Any]] = []
    if let lane = step.lane { params.append(["name": "lane", "value": lane.rawValue, "excluded": true]) }
    if let by = step.resolvedBy { params.append(["name": "resolvedBy", "value": by, "excluded": true]) }
    if !params.isEmpty { j["parameters"] = params }
    return j
  }

  /// Tool call arguments and results in the record are already redacted by the catalogue.
  private static func toolStep(_ c: ToolCallRecord, name: String? = nil) -> [String: Any] {
    let start = ms(c.startedAt)
    var j: [String: Any] = [
      "name": name ?? "Tool \(c.tool) (\(c.purpose.rawValue))",
      "status": c.ok ? "passed" : "failed",
      "stage": "finished",
      "start": start, "stop": start + Int(c.durationMs.isFinite ? max(0, c.durationMs) : 0),
      "parameters": [["name": "arguments", "value": c.argumentsJSON], ["name": "attempts", "value": String(c.attempts)]] as [[String: Any]],
    ]
    var details: [String: Any] = [:]
    if let e = c.error { details["message"] = e }
    if let p = c.policy { details["trace"] = "policy: \(p)" }
    if !details.isEmpty { j["statusDetails"] = details }
    return j
  }

  // MARK: container, environment

  /// Setup and teardown tool calls become one container whose `befores` and `afters` apply to every scenario.
  private static func container(_ r: RunResult, children: [String], out: URL) throws {
    var befores: [[String: Any]] = []
    for item in r.plan?.items ?? [] {
      for c in item.toolCalls ?? [] { befores.append(toolStep(c, name: "Prerequisite \(item.predicate.raw): tool \(c.tool)")) }
    }
    for c in r.setupCalls ?? [] { befores.append(toolStep(c, name: "Setup: tool \(c.tool)")) }
    let afters = (r.teardownCalls ?? []).map { toolStep($0, name: "Teardown: tool \($0.tool)") }
    guard !befores.isEmpty || !afters.isEmpty, !children.isEmpty else { return }
    let starts = (befores + afters).compactMap { $0["start"] as? Int }
    let stops = (befores + afters).compactMap { $0["stop"] as? Int }
    let uuid = stableUUID("\(r.runId)/container")
    let c: [String: Any] = [
      "uuid": uuid, "children": children, "befores": befores, "afters": afters,
      "start": starts.min() ?? ms(r.startedAt), "stop": stops.max() ?? ms(r.startedAt),
    ]
    try write(c, to: out.appendingPathComponent("\(uuid)-container.json"))
  }

  /// https://allurereport.org/docs/how-it-works-environment-file/ : key=value lines.
  private static func environment(_ r: RunResult, out: URL) throws {
    var lines = ["Device=\(r.device.name)", "Platform=\(r.device.platform.rawValue) \(r.device.osVersion)", "ModelPolicy=\(r.modelPolicy)",
                 "Tool=\(r.tool)", "RunId=\(r.runId)"]
    for e in r.reportableEnvironment { lines.append("\(e.key.replacingOccurrences(of: " ", with: "_"))=\(e.value.replacingOccurrences(of: "\n", with: " "))") }
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: out.appendingPathComponent("environment.properties"), options: .atomic)
  }

  // MARK: helpers

  /// Passed, but only after a retry: a tool call that needed more than one attempt, or a tag that says so.
  private static func isFlaky(_ s: ScenarioResult) -> Bool {
    s.tags.contains { $0.lowercased() == "flaky" || $0.lowercased() == "@flaky" }
      || (s.status == .passed && s.steps.contains { ($0.toolCalls ?? []).contains { $0.ok && $0.attempts > 1 } })
  }

  private static func descriptionText(_ r: RunResult) -> String? {
    var parts: [String] = []
    if let w = r.warnings, !w.isEmpty { parts.append("Warnings:\n" + w.map { "- \($0)" }.joined(separator: "\n")) }
    if let b = r.blocked { parts.append("Blocked (\(b.kind.rawValue)): \(b.message)") }
    return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
  }

  /// "Name [row 2]" -> ("Name", "2").
  static func outlineParts(_ name: String) -> (String, String?) {
    guard name.hasSuffix("]"), let open = name.range(of: " [row ", options: .backwards) else { return (name, nil) }
    let row = String(name[open.upperBound..<name.index(before: name.endIndex)])
    return row.allSatisfy(\.isNumber) && !row.isEmpty ? (String(name[..<open.lowerBound]), row) : (name, nil)
  }

  private static func attachScreenshot(_ path: String?, name: String, out: URL, runDir: URL) -> [String: Any]? {
    guard let rel = relativeArtifactPath(path, runDir: runDir) else { return nil }
    let src = runDir.appendingPathComponent(rel)
    guard FileManager.default.fileExists(atPath: src.path) else { return nil }
    let ext = src.pathExtension.isEmpty ? "png" : src.pathExtension.lowercased()
    let uuid = stableUUID("attachment/\(rel)")
    let file = "\(uuid)-attachment.\(ext)"
    let dest = out.appendingPathComponent(file)
    if !FileManager.default.fileExists(atPath: dest.path) { guard (try? FileManager.default.copyItem(at: src, to: dest)) != nil else { return nil } }
    return ["name": name, "source": file, "type": ext == "png" ? "image/png" : ext == "jpg" || ext == "jpeg" ? "image/jpeg" : "application/octet-stream"]
  }

  private static func attachText(_ text: String, name: String, uuid: String, out: URL) -> [String: Any]? {
    let file = "\(uuid)-attachment.txt"
    guard (try? Data(text.utf8).write(to: out.appendingPathComponent(file), options: .atomic)) != nil else { return nil }
    return ["name": name, "source": file, "type": "text/plain"]
  }

  private static func write(_ json: [String: Any], to url: URL) throws {
    try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]).write(to: url, options: .atomic)
  }

  private static func ms(_ d: Date) -> Int { Int((d.timeIntervalSince1970 * 1000).rounded()) }

  private static func digest(_ s: String) -> String {
    SHA256.hash(data: Data(s.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
  }

  /// A UUID that depends only on the text, so rendering the same run twice gives the same file names.
  static func stableUUID(_ s: String) -> String {
    var b = Array(SHA256.hash(data: Data(s.utf8)).prefix(16))
    b[6] = (b[6] & 0x0F) | 0x50; b[8] = (b[8] & 0x3F) | 0x80
    let h = b.map { String(format: "%02x", $0) }.joined()
    let c = Array(h)
    return String(c[0..<8]) + "-" + String(c[8..<12]) + "-" + String(c[12..<16]) + "-" + String(c[16..<20]) + "-" + String(c[20..<32])
  }
}
