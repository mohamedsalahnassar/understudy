import XCTest
@testable import ToolKit
import UnderstudyCore

final class MCPTests: ToolKitTestCase {
  func yaml(_ mode: String, extra: String = "", policy: String = "") -> String {
    """
    environments:
      staging: { base_url: "http://127.0.0.1:PORT" }
    sources:
      - mcp: { name: things, command: python3, args: [scripts/mcp_server.py, \(mode)]\(extra) }
    \(policy)
    """
  }

  func check(_ mode: String) async throws {
    let c = try catalog(yaml(mode, policy: "policy: { mutating_requires: [env in (staging)], deny: ['*.make_thing'] }"))
    let tools = try await c.tools()
    XCTAssertEqual(Set(tools.map(\.name)), ["things.get_thing", "things.delete_thing", "things.down", "things.echo_meta"], "make_thing is denied")
    XCTAssertTrue(tools.first { $0.name == "things.get_thing" }!.readOnly)
    let del = tools.first { $0.name == "things.delete_thing" }!
    XCTAssertFalse(del.readOnly); XCTAssertTrue(del.destructive)
    XCTAssertEqual(del.kind, .mcp)
    let ok = await c.call("things.get_thing", argumentsJSON: #"{"id":"7"}"#, purpose: .probe)
    XCTAssertTrue(ok.ok, ok.error ?? ""); XCTAssertTrue(ok.resultJSON!.contains(mode), ok.resultJSON ?? "")
    let notFound = await c.call("things.get_thing", argumentsJSON: #"{"id":"missing"}"#, purpose: .probe)
    XCTAssertTrue(notFound.ok); XCTAssertTrue(notFound.resultJSON!.contains("not_found"))
    let down = await c.call("things.down", argumentsJSON: "{}", purpose: .probe)
    XCTAssertFalse(down.ok); XCTAssertTrue(down.error!.hasPrefix("environment:"), down.error ?? "")
    let denied = await c.call("things.make_thing", argumentsJSON: "{}", purpose: .prerequisite)
    XCTAssertFalse(denied.ok); XCTAssertTrue(denied.policy!.hasPrefix("denied"))
    await c.shutdown()
  }

  func testStatelessHandshake() async throws { try await check("stateless") }
  func testLegacyInitializeFallback() async throws { try await check("legacy") }

  func testToolsFilterAndTraceparentAndSecret() async throws {
    let c = try catalog(yaml("legacy", extra: ", tools: [echo_meta, get_*]"), traceparent: "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01")
    let listed = Set(try await c.tools().map(\.name))
    XCTAssertEqual(listed, ["things.echo_meta", "things.get_thing"])
    let r = await c.call("things.echo_meta", argumentsJSON: #"{"token":"secret://env/FIXTURE_TOKEN"}"#, purpose: .probe)
    XCTAssertTrue(r.ok, r.error ?? "")
    XCTAssertTrue(r.resultJSON!.contains("0af7651916cd43dd8448eb211c80319c"), r.resultJSON ?? "")
    XCTAssertFalse(r.resultJSON!.contains(fakeSecret)); XCTAssertTrue(r.resultJSON!.contains("secret://env/FIXTURE_TOKEN"))
    await c.shutdown()
  }

  func testUnstartableServerIsAnEnvironmentError() async throws {
    let c = try catalog("""
    sources:
      - mcp: { name: gone, command: /nonexistent/server }
    """)
    let r = await c.call("gone.anything", argumentsJSON: "{}", purpose: .probe)
    XCTAssertFalse(r.ok); XCTAssertTrue(r.error!.hasPrefix("environment:"), r.error ?? "")
    let errs = await c.sourceErrors()
    XCTAssertNotNil(errs["gone"])
  }

  // Shop fixture assumptions: paths relative to the suite folder, empty-args body.
  func testRelativePathsResolveFromSuiteFolder() async throws {
    let sub = dir.appendingPathComponent("playbooks/deep")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try writeTools("""
    environments:
      local: { base_url: "http://127.0.0.1:PORT" }
    sources:
      - openapi: specs/shop.yaml
        name: shop-api
      - script: { name: echo, run: "python3 -I scripts/echo_script.py", mutating: false }
      - mcp: { name: things, command: python3, args: ["-I", "scripts/mcp_server.py", legacy] }
    """)
    let c = try SuiteToolCatalog.discover(ToolCatalogOptions(searchFrom: sub, auditURL: auditFile))
    let listedTools = try await c.tools()
    let names = Set(listedTools.map(\.name))
    XCTAssertTrue(names.contains("shop-api.getOrder") && names.contains("echo.run") && names.contains("things.get_thing"), "\(names)")
    let r = await c.call("echo.run", argumentsJSON: "{}", purpose: .probe)
    XCTAssertTrue(r.ok, r.error ?? "")
    await c.shutdown()
  }

  func testEmptyArgsSendsEmptyJSONBody() async throws {
    let c = try catalog(standardYAML(), env: "staging", approvals: ["shop-api.clearFaults"])
    let r = await c.call("shop-api.clearFaults", argumentsJSON: "{}", purpose: .prerequisite)
    XCTAssertTrue(r.ok, r.error ?? "")
    XCTAssertTrue(r.resultJSON!.contains(#""body":{}"#), r.resultJSON ?? "")
  }
}
