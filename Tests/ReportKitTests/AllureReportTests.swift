import Foundation
import Testing
import UnderstudyCore
@testable import ReportKit

/// A run with every feature the Allure and OTel reports map: tool calls with traceparent, setup, teardown, plan,
/// a pop-up, an outline row, healed and pending-review steps, a failure, an agent error and a secret that must not leak.
enum RichRun {
  static let trace = "4bf92f3577b34da6a3ce929d0e0e4736"
  static let stepSpan = "00f067aa0ba902b7"
  static let secret = "hunter2-SECRET"

  static func call(_ id: String, _ tool: String, _ purpose: ToolCallPurpose, ok: Bool = true, span: String, attempts: Int = 1) -> ToolCallRecord {
    ToolCallRecord(id: id, tool: tool, purpose: purpose, argumentsJSON: "{\"sku\":\"A1\"}", resultJSON: "{\"ok\":true}", ok: ok,
                   error: ok ? nil : "HTTP 500", policy: "allowed: read-only", attempts: attempts,
                   startedAt: Date(timeIntervalSince1970: 1_797_757_201), durationMs: 120,
                   traceparent: "00-\(trace)-\(span)-01")
  }

  static func build(shots: URL? = nil) -> RunResult {
    var s1 = Fixtures.step(1, "Given", "I am on the login tab", lane: .memory, ms: 200, by: "memory: id=Login", shot: 1)
    var s2 = Fixtures.step(2, "When", "I enter \"\(secret)\" into the \"Password\" field", lane: .tree, ms: 500, by: "mlx tree: @e7",
                           shot: 2, models: [ModelUsage(provider: "mlx:Qwen3-VL-2B", lane: .tree, latencyMs: 400, promptTokens: 900, outputTokens: 30)])
    s2.change = ChangeClassification(kind: .renamed, reason: "label changed", classifier: "rule: rename")
    s2.pendingReview = true
    s1.interruptions = [Interruption(title: "Notifications", text: "Allow?", action: "dismiss", button: "Not now", rule: "built-in", screenshotPath: "steps/popup-01.png")]
    var s3 = Fixtures.step(3, "Then", "the order exists in the backend", lane: .heuristic, ms: 900, by: "tool check", shot: 3)
    s3.toolCalls = [call("c1", "shop-api.get_order", .check, span: stepSpan, attempts: 2)]
    let ok = ScenarioResult(name: "Checkout [row 2]", tags: ["smoke"], status: .passed, steps: [s1, s2, s3], durationMs: 1600)
    let failed = ScenarioResult(name: "Login welcome", tags: [], status: .failed, steps: [
      Fixtures.step(1, "Then", "I should see \"Welcome\"", lane: .judge, ms: 700, status: .failed, deviation: .assertionFailed, message: "not on screen"),
      Fixtures.step(2, "And", "I tap \"OK\"", lane: nil, ms: 0, status: .skipped),
    ], durationMs: 700)
    let broken = ScenarioResult(name: "Model died", tags: [], status: .error, steps: [
      Fixtures.step(1, "Given", "x", lane: .tree, ms: 10, status: .error, deviation: .infrastructure, message: "sidecar down"),
    ], durationMs: 10)
    var r = Fixtures.run([ok, failed, broken], status: .error)
    r.setupCalls = [call("s1", "shop-api.reset", .manual, span: "1111111111111111")]
    r.teardownCalls = [call("t1", "shop-api.cleanup", .teardown, span: "2222222222222222")]
    r.plan = RunPlan(items: [PlanItem(predicate: Predicate(raw: "user.logged_in", name: "user.logged_in"),
                                      strategy: .tool, detail: "shop-api.create_user", satisfied: true, durationMs: 90,
                                      toolCalls: [call("p1", "shop-api.create_user", .prerequisite, span: "3333333333333333")])])
    return r
  }

  static func tempDir() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("t30-\(UUID().uuidString)") }
}

@Suite struct AllureReportTests {
  private func render(_ r: RunResult = RichRun.build()) throws -> (dir: URL, results: [[String: Any]], files: [String]) {
    let dir = RichRun.tempDir()
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("steps"), withIntermediateDirectories: true)
    for n in ["001", "002", "003"] { try Data([0x89, 0x50]).write(to: dir.appendingPathComponent("steps/\(n).png")) }
    try Data([0x89, 0x50]).write(to: dir.appendingPathComponent("steps/popup-01.png"))
    try ReportWriter.write(r, runDir: dir, extra: [.allure])
    let out = dir.appendingPathComponent("allure-results")
    let files = try FileManager.default.contentsOfDirectory(atPath: out.path).sorted()
    let results = try files.filter { $0.hasSuffix("-result.json") }.map {
      try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: out.appendingPathComponent($0))) as? [String: Any])
    }
    return (dir, results, files)
  }

  @Test func statusMapping() {
    #expect(AllureReport.status(.passed) == "passed")
    #expect(AllureReport.status(.failed, deviation: .assertionFailed) == "failed")
    #expect(AllureReport.status(.failed, deviation: .infrastructure) == "broken")
    #expect(AllureReport.status(.error) == "broken")
    #expect(AllureReport.status(.skipped) == "skipped")
  }

  @Test func oneResultPerScenarioWithDocumentedFields() throws {
    let (_, results, files) = try render()
    #expect(results.count == 3)
    let statuses = results.map { $0["status"] as? String ?? "" }
    #expect(statuses == ["passed", "failed", "broken"])
    let allowedStatus: Set = ["failed", "broken", "passed", "skipped", "unknown"]
    let allowedKeys: Set = ["uuid", "historyId", "testCaseId", "fullName", "name", "description", "descriptionHtml", "links", "labels", "parameters",
                            "attachments", "status", "statusDetails", "stage", "start", "stop", "steps", "precondition", "expectedResult"]
    let uuid = try #require(try? Regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"))
    for r in results {
      #expect(Set(r.keys).isSubset(of: allowedKeys), "unknown keys: \(Set(r.keys).subtracting(allowedKeys))")
      #expect((r["uuid"] as? String)?.wholeMatch(of: uuid) != nil)
      #expect(allowedStatus.contains(r["status"] as? String ?? ""))
      #expect((r["start"] as? Int ?? 0) > 0 && (r["stop"] as? Int ?? 0) >= (r["start"] as? Int ?? 0))
      for l in r["labels"] as? [[String: String]] ?? [] { #expect(l["name"] != nil && l["value"] != nil) }
      checkSteps(r["steps"] as? [[String: Any]] ?? [])
      for a in r["attachments"] as? [[String: Any]] ?? [] { #expect(files.contains(a["source"] as? String ?? "?")) }
    }
    #expect(Set(results.compactMap { $0["uuid"] as? String }).count == 3)
    #expect(files.contains("environment.properties"))
  }

  private func checkSteps(_ steps: [[String: Any]]) {
    let keys: Set = ["name", "status", "statusDetails", "stage", "start", "stop", "steps", "parameters", "attachments"]
    for s in steps {
      #expect(Set(s.keys).isSubset(of: keys), "unknown step keys: \(Set(s.keys).subtracting(keys))")
      #expect(s["name"] is String && s["status"] is String)
      for p in s["parameters"] as? [[String: Any]] ?? [] { #expect(p["name"] is String && p["value"] is String) }
      for a in s["attachments"] as? [[String: Any]] ?? [] { #expect(a["name"] is String && a["source"] is String && a["type"] is String) }
      checkSteps(s["steps"] as? [[String: Any]] ?? [])
    }
  }

  @Test func screenshotsAreCopiedAsAttachments() throws {
    let (dir, results, files) = try render()
    let ok = results[0]
    let steps = try #require(ok["steps"] as? [[String: Any]])
    let shot = try #require((steps[0]["attachments"] as? [[String: Any]])?.first)
    let source = try #require(shot["source"] as? String)
    #expect(source.hasSuffix("-attachment.png") && shot["type"] as? String == "image/png")
    #expect(files.contains(source))
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("allure-results/\(source)").path))
    // the pop-up screenshot is a sub-step attachment
    let sub = try #require(steps[0]["steps"] as? [[String: Any]])
    #expect((sub[0]["name"] as? String)?.contains("Notifications") == true)
    #expect((sub[0]["attachments"] as? [[String: Any]])?.count == 1)
  }

  @Test func labelsParametersAndFlags() throws {
    let (_, results, _) = try render()
    let labels = (results[0]["labels"] as? [[String: String]] ?? []).map { "\($0["name"]!)=\($0["value"]!)" }
    #expect(labels.contains("feature=Login (sample data)"))
    #expect(labels.contains("suite=sample-login"))
    #expect(labels.contains("platform=ios"))
    #expect(labels.contains("tag=smoke"))
    #expect(labels.contains("lane=L0"))
    #expect(labels.contains("healed=true"))
    #expect(labels.contains("pendingReview=true"))
    #expect(labels.contains("flaky=true"))          // a tool call needed 2 attempts and then passed
    #expect((results[0]["statusDetails"] as? [String: Any])?["flaky"] as? Bool == true)
    #expect(results[0]["name"] as? String == "Checkout")
    let params = try #require(results[0]["parameters"] as? [[String: Any]])
    #expect(params.first?["name"] as? String == "row" && params.first?["value"] as? String == "2")
    #expect((results[1]["parameters"] as? [[String: Any]])?.isEmpty == true)
    // an outline row has its own history id, the same name without a row does not collide
    #expect(results[0]["historyId"] as? String != results[0]["testCaseId"] as? String)
  }

  @Test func failureAndErrorDetails() throws {
    let (_, results, _) = try render()
    let d = try #require(results[1]["statusDetails"] as? [String: Any])
    #expect((d["message"] as? String)?.contains("Step 1 failed") == true)
    #expect((d["trace"] as? String)?.contains("FAILED") == true)
    let steps = try #require(results[1]["steps"] as? [[String: Any]])
    #expect(steps.map { $0["status"] as? String } == ["failed", "skipped"])
    // infrastructure failure and agent error are "broken"
    #expect((results[2]["steps"] as? [[String: Any]])?.first?["status"] as? String == "broken")
  }

  @Test func containerHoldsSetupAndTeardown() throws {
    let (dir, results, files) = try render()
    let name = try #require(files.first { $0.hasSuffix("-container.json") })
    let c = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("allure-results/\(name)"))) as? [String: Any])
    let keys: Set = ["uuid", "start", "stop", "children", "befores", "afters"]
    #expect(Set(c.keys) == keys)
    #expect(Set(c["children"] as? [String] ?? []) == Set(results.compactMap { $0["uuid"] as? String }))
    let befores = (c["befores"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    #expect(befores.contains { $0.contains("Prerequisite user.logged_in") } && befores.contains { $0.contains("Setup") })
    #expect((c["afters"] as? [[String: Any]])?.count == 1)
  }

  @Test func blockedRunIsSkippedWithTheReason() throws {
    var r = Fixtures.run([ScenarioResult(name: "S", tags: [], status: .skipped, steps: [], durationMs: 0)], status: .skipped)
    r.blocked = BlockedReason(kind: .prerequisite, message: "no tool can make user.logged_in", predicate: "user.logged_in")
    let (_, results, _) = try render(r)
    #expect(results[0]["status"] as? String == "skipped")
    let d = try #require(results[0]["statusDetails"] as? [String: Any])
    #expect((d["message"] as? String)?.contains("no tool can make user.logged_in") == true)
  }

  @Test func reRenderingGivesTheSameFilesAndDropsStaleOnes() throws {
    let r = RichRun.build()
    let a = try render(r)
    try Data("stale".utf8).write(to: a.dir.appendingPathComponent("allure-results/zzz-result.json"))
    try ReportWriter.write(r, runDir: a.dir, extra: [.allure])
    let files = try FileManager.default.contentsOfDirectory(atPath: a.dir.appendingPathComponent("allure-results").path).sorted()
    #expect(files == a.files)
  }

  @Test func defaultsStayUnchanged() throws {
    let dir = RichRun.tempDir()
    try ReportWriter.write(RichRun.build(), runDir: dir)
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("allure-results").path))
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("trace.otlp.json").path))
    let html = try String(contentsOf: dir.appendingPathComponent("report.html"), encoding: .utf8)
    #expect(!html.contains("Allure") && !html.contains("OpenTelemetry"))
  }

  @Test func htmlListsTheExtraFiles() throws {
    let dir = RichRun.tempDir()
    try ReportWriter.write(RichRun.build(), runDir: dir, extra: [.allure, .otel])
    let html = try String(contentsOf: dir.appendingPathComponent("report.html"), encoding: .utf8)
    #expect(html.contains("allure-results/ (Allure)") && html.contains("trace.otlp.json (OpenTelemetry)"))
  }

  @Test func formatListParsing() throws {
    #expect(try ExtraReports.parse("allure,otel") == [.allure, .otel])
    #expect(try ExtraReports.parse("html, junit") == [])
    #expect(throws: (any Error).self) { try ExtraReports.parse("allure,pdf") }
  }
}
