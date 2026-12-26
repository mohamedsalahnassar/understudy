import Foundation
import Testing
import UnderstudyCore
@testable import ReportKit

@Suite struct BlockedReportTests {
  static func blockedRun() -> RunResult {
    var check = Fixtures.step(2, "And", "the backend confirms the order [in-backend]", lane: nil, ms: 30)
    check.status = .skipped
    check.toolCalls = [ToolCallRecord(id: "1", tool: "orders-mcp.get_order", purpose: .check, argumentsJSON: #"{"order_id":"A-1"}"#,
                                      ok: false, error: "environment: HTTP 503", policy: "allowed: read-only", startedAt: Date(), durationMs: 4)]
    var r = Fixtures.run([ScenarioResult(name: "Buy", tags: [], status: .skipped, steps: [check], durationMs: 40)], status: .skipped)
    r.blocked = BlockedReason(kind: .environment, message: "[in-backend] orders-mcp.get_order: environment: HTTP 503", tool: "orders-mcp.get_order")
    let p = Predicate(raw: "user.logged_in(role=retail)", name: "user.logged_in", args: ["role": "retail"])
    r.plan = RunPlan(items: [PlanItem(predicate: p, strategy: .tool, detail: "shop-api.create_test_user(role=retail) → open shop://session", satisfied: true, durationMs: 120)])
    r.teardownCalls = [ToolCallRecord(id: "2", tool: "shop-api.cancel_order", purpose: .teardown, argumentsJSON: #"{"order_id":"A-1"}"#,
                                      resultJSON: #"{"status":"CANCELLED"}"#, ok: true, startedAt: Date(), durationMs: 3)]
    return r
  }

  @Test func everyFormatSaysBlocked() throws {
    let r = Self.blockedRun()
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("blocked-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try ReportWriter.write(r, runDir: dir)
    func read(_ f: String) throws -> String { try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8) }
    #expect(try read("junit.xml").contains(#"<skipped message="blocked: [in-backend] orders-mcp.get_order: environment: HTTP 503"/>"#))
    let ctrf = try JSONSerialization.jsonObject(with: Data(read("ctrf.json").utf8)) as? [String: Any]
    let results = ctrf?["results"] as? [String: Any]
    #expect(((results?["extra"] as? [String: Any])?["blocked"] as? [String: Any])?["kind"] as? String == "environment")
    #expect((results?["summary"] as? [String: Any])?["skipped"] as? Int == 1)
    let test = (results?["tests"] as? [[String: Any]])?.first
    #expect((test?["extra"] as? [String: Any])?["blocked"] != nil)
    let html = try read("report.html")
    #expect(html.contains("Blocked: the app was not judged") && html.contains(">Plan<") && html.contains(">Teardown<"))
    #expect(html.contains("orders-mcp.get_order (check, failed"))
    let md = try read("summary.md")
    #expect(md.contains("**Blocked (environment):**") && md.contains("### Plan") && md.contains("### Teardown") && md.contains("### Backend checks"))
  }
}
