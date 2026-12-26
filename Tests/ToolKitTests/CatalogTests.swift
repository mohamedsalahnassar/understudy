import XCTest
@testable import ToolKit
import UnderstudyCore

final class ConfigTests: ToolKitTestCase {
  func testFindsToolsFileByWalkingUp() throws {
    try writeTools(standardYAML())
    let deep = dir.appendingPathComponent("a/b/c"); try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
    XCTAssertEqual(ToolsConfig.find(from: deep)?.standardizedFileURL.path, dir.appendingPathComponent(".suite/tools.yaml").standardizedFileURL.path)
  }

  func testUnknownKeyNamesFileAndLine() throws {
    try writeTools("environments: {}\nsources:\n  - script: { name: x, run: y, bogus: 1 }\n")
    XCTAssertThrowsError(try catalog()) { e in
      let s = "\(e)"
      XCTAssertTrue(s.contains("tools.yaml:3"), s); XCTAssertTrue(s.contains("bogus"), s)
    }
    try writeTools("sources:\n  - openapi: a.yaml\npolicy:\n  nonsense: true\n")
    XCTAssertThrowsError(try catalog()) { XCTAssertTrue("\($0)".contains("tools.yaml:4"), "\($0)") }
  }

  func testBadYAMLIsAClearError() throws {
    try writeTools("sources: [unclosed\n")
    XCTAssertThrowsError(try catalog()) { XCTAssertTrue("\($0)".contains("invalid YAML"), "\($0)") }
  }

  func testEnvironmentSelection() throws {
    try writeTools(standardYAML())
    XCTAssertEqual(try catalog().activeEnvironment, "staging")                        // first profile
    XCTAssertEqual(try catalog(env: "prod").activeEnvironment, "prod")
    XCTAssertThrowsError(try catalog(env: "nope")) { XCTAssertTrue("\($0)".contains("staging, prod"), "\($0)") }
  }

  func testEnvPlaceholderFilledFromProfile() async throws {
    try writeTools("""
    environments:
      staging: { token_name: ABC }
    sources:
      - script: { name: s, run: "scripts/echo_script.py {{env.token_name}}", inputs: { user: string }, mutating: false }
    """)
    let c = try catalog()
    let r = await c.call("s.run", argumentsJSON: #"{"user":"u"}"#, purpose: .manual)
    XCTAssertTrue(r.ok, r.error ?? "")
    try writeTools("environments:\n  staging: {}\nsources:\n  - script: { name: s, run: \"x {{env.missing}}\", mutating: false }\n")
    XCTAssertThrowsError(try catalog()) { XCTAssertTrue("\($0)".contains("env.missing"), "\($0)") }
  }
}

final class PolicyTests: ToolKitTestCase {
  func testMutatingToolDeniedByDefault() async throws {
    let c = try catalog(standardYAML(policy: ""))                       // no policy block: read-only by default
    let r = await c.call("shop-api.addToCart", argumentsJSON: #"{"cartId":"c1","sku":"A"}"#, purpose: .prerequisite)
    XCTAssertFalse(r.ok); XCTAssertTrue(r.policy?.hasPrefix("denied") ?? false, r.policy ?? "nil")
    XCTAssertNil(r.resultJSON)
    let ro = await c.call("shop-api.getOrder", argumentsJSON: #"{"orderId":"o1"}"#, purpose: .check)
    XCTAssertTrue(ro.ok, ro.error ?? ""); XCTAssertEqual(ro.policy, "allowed: read-only")
  }

  func testApprovalOverridesReadOnlyDefault() async throws {
    let c = try catalog(standardYAML(policy: ""), approvals: ["shop-api.addToCart"])
    let r = await c.call("shop-api.addToCart", argumentsJSON: #"{"cartId":"c1","sku":"A"}"#, purpose: .prerequisite)
    XCTAssertTrue(r.ok, r.error ?? ""); XCTAssertTrue(r.policy?.hasPrefix("allowed") ?? false)
  }

  func testEnvironmentGate() async throws {
    let staging = try catalog(env: "staging")
    let ok = await staging.call("shop-api.addToCart", argumentsJSON: #"{"cartId":"c1","sku":"A"}"#, purpose: .prerequisite)
    XCTAssertTrue(ok.ok, ok.error ?? ""); XCTAssertEqual(ok.policy, "allowed: mutating in staging")
    let prod = try catalog(env: "prod", approvals: ["shop-api.addToCart"])      // approval cannot lift the environment gate
    let no = await prod.call("shop-api.addToCart", argumentsJSON: #"{"cartId":"c1","sku":"A"}"#, purpose: .prerequisite)
    XCTAssertFalse(no.ok); XCTAssertTrue(no.policy?.contains("env in (staging, uat)") ?? false, no.policy ?? "")
    let read = await prod.call("shop-api.getOrder", argumentsJSON: #"{"orderId":"o"}"#, purpose: .check)
    XCTAssertTrue(read.ok)                                                      // read-only tools are fine in prod
  }

  func testDenyHidesAndBlocks() async throws {
    let c = try catalog(standardYAML(policy: "policy:\n  mutating_requires: [env in (staging)]\n  deny: [\"*.delete_*\"]\n"))
    let names = try await c.tools().map(\.name)
    XCTAssertFalse(names.contains("shop-api.delete_account")); XCTAssertTrue(names.contains("shop-api.getOrder"))
    let r = await c.call("shop-api.delete_account", argumentsJSON: #"{"id":"1"}"#, purpose: .manual)
    XCTAssertFalse(r.ok); XCTAssertTrue(r.policy?.hasPrefix("denied") ?? false)
  }

  func testConfirmNeedsApprovalOrCIPreapproval() async throws {
    let base = "policy:\n  mutating_requires: [env in (staging)]\n  confirm: [cancel_order, cancelOrder]\n"
    let denied = try await catalog(standardYAML(policy: base)).call("shop-api.cancelOrder", argumentsJSON: #"{"orderId":"o1"}"#, purpose: .teardown)
    XCTAssertFalse(denied.ok); XCTAssertTrue(denied.policy?.contains("needs confirmation") ?? false, denied.policy ?? "")
    let approved = try await catalog(standardYAML(policy: base), approvals: ["shop-api.cancelOrder"])
      .call("shop-api.cancelOrder", argumentsJSON: #"{"orderId":"o1"}"#, purpose: .teardown)
    XCTAssertTrue(approved.ok, approved.error ?? "")
    let pre = try await catalog(standardYAML(policy: base + "  ci_preapproved: [shop-api.cancelOrder]\n"))
      .call("shop-api.cancelOrder", argumentsJSON: #"{"orderId":"o1"}"#, purpose: .teardown)
    XCTAssertTrue(pre.ok, pre.error ?? ""); XCTAssertTrue(pre.policy?.contains("pre-approved") ?? false)
  }

  func testUnknownToolAndBadArguments() async throws {
    let c = try catalog()
    let u = await c.call("nope.nothing", argumentsJSON: "{}", purpose: .manual)
    XCTAssertFalse(u.ok); XCTAssertTrue(u.error?.contains("unknown tool") ?? false)
    let b = await c.call("shop-api.getOrder", argumentsJSON: "[1]", purpose: .manual)
    XCTAssertFalse(b.ok); XCTAssertTrue(b.error?.contains("invalid arguments") ?? false)
    let m = await c.call("shop-api.getOrder", argumentsJSON: "{}", purpose: .manual)
    XCTAssertFalse(m.ok); XCTAssertTrue(m.error?.contains("missing") ?? false, m.error ?? "")
  }
}

final class OpenAPITests: ToolKitTestCase {
  func testToolsAreQualifiedAndFlagged() async throws {
    let c = try catalog()
    let specs = try await c.tools()
    let byName = Dictionary(uniqueKeysWithValues: specs.map { ($0.name, $0) })
    XCTAssertTrue(byName["shop-api.getOrder"]!.readOnly)
    XCTAssertFalse(byName["shop-api.addToCart"]!.readOnly)
    XCTAssertTrue(byName["shop-api.cancelOrder"]!.destructive)
    XCTAssertTrue(byName["shop-api.lookupAccount"]!.readOnly, "x-read-only POST")
    XCTAssertEqual(byName["shop-api.getOrder"]!.kind, .openapi)
    let schema = JSON.parse(byName["shop-api.addToCart"]!.inputSchemaJSON!) as! [String: Any]
    XCTAssertEqual(Set((schema["properties"] as! [String: Any]).keys), ["cartId", "dry", "sku", "qty"])
    XCTAssertEqual(Set(schema["required"] as! [String]), ["cartId", "sku"])
  }

  func testAllowListLimitsOperations() async throws {
    let c = try catalog(standardYAML().replacingOccurrences(of: "name: shop-api", with: "name: shop-api\n    allow: [getOrder]"))
    let listed = try await c.tools().filter { $0.source == "shop-api" }.map(\.name)
    XCTAssertEqual(listed, ["shop-api.getOrder"])
  }

  func testPathQueryBodyMapping() async throws {
    let c = try catalog(env: "staging", traceparent: "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01")
    let r = await c.call("shop-api.addToCart", argumentsJSON: #"{"cartId":"c 9","dry":true,"sku":"SKU-1","qty":"2"}"#, purpose: .prerequisite)
    XCTAssertTrue(r.ok, r.error ?? "")
    let o = JSON.parse(r.resultJSON!) as! [String: Any]
    XCTAssertEqual(o["cart"] as? String, "c%209")                                // path parameter, percent-encoded on the wire
    XCTAssertEqual((o["query"] as? [String: Any])?["dry"] as? [String], ["true"])
    let body = o["body"] as! [String: Any]
    XCTAssertEqual(body["sku"] as? String, "SKU-1"); XCTAssertEqual(body["qty"] as? Int, 2)   // "2" coerced to integer
    XCTAssertNil(body["cartId"]); XCTAssertNil(body["dry"])
    XCTAssertEqual(o["traceparent"] as? String, "00-0af7651916cd43dd8448eb211c80319c-b7ad6b7169203331-01")
  }

  func testArrayQueryParameter() async throws {
    let r = await (try catalog()).call("shop-api.searchTags", argumentsJSON: #"{"tag":["a","b"]}"#, purpose: .probe)
    XCTAssertEqual(((JSON.parse(r.resultJSON!) as! [String: Any])["tags"]) as? [String], ["a", "b"])
  }

  func test404IsAnAnswerAnd503IsTheEnvironment() async throws {
    let c = try catalog()
    let missing = await c.call("shop-api.getOrder", argumentsJSON: #"{"orderId":"missing"}"#, purpose: .check)
    XCTAssertFalse(missing.ok); XCTAssertEqual(missing.error, "HTTP 404")
    XCTAssertFalse(missing.error!.hasPrefix("environment:"))
    XCTAssertTrue(missing.resultJSON?.contains("no such order") ?? false)
    let down = await c.call("shop-api.downEndpoint", argumentsJSON: "{}", purpose: .check)
    XCTAssertFalse(down.ok); XCTAssertTrue(down.error!.hasPrefix("environment:"), down.error ?? "")
  }

  func testConnectionRefusedIsEnvironment() async throws {
    let y = standardYAML().replacingOccurrences(of: "http://127.0.0.1:\(port)", with: "http://127.0.0.1:1")
    let r = await (try catalog(y.replacingOccurrences(of: "PORT", with: "1"))).call("shop-api.getOrder", argumentsJSON: #"{"orderId":"o"}"#, purpose: .check)
    XCTAssertFalse(r.ok); XCTAssertTrue(r.error!.hasPrefix("environment:"), r.error ?? "")
  }
}

final class ScriptTests: ToolKitTestCase {
  func testScriptRoundTrip() async throws {
    let c = try catalog()
    let spec = try await c.tools().first { $0.name == "echo.run" }!
    XCTAssertEqual(spec.kind, .script); XCTAssertTrue(spec.readOnly)
    let r = await c.call("echo.run", argumentsJSON: #"{"user":"u1","points":"7"}"#, purpose: .prerequisite)
    XCTAssertTrue(r.ok, r.error ?? "")
    let o = JSON.parse(r.resultJSON!) as! [String: Any]
    XCTAssertEqual(o["balance"] as? Int, 42); XCTAssertEqual((o["echo"] as! [String: Any])["points"] as? Int, 7)
    let alias = await c.call("echo", argumentsJSON: #"{"user":"u1","points":1}"#, purpose: .prerequisite)   // bare source name
    XCTAssertTrue(alias.ok, alias.error ?? "")
  }

  func testMissingInputAndBadOutput() async throws {
    let c = try catalog(standardYAML().replacingOccurrences(of: "sources:", with: "sources:\n  - script: { name: bad, run: scripts/bad_script.py, mutating: false }"))
    let missing = await c.call("echo.run", argumentsJSON: #"{"points":1}"#, purpose: .manual)
    XCTAssertFalse(missing.ok); XCTAssertTrue(missing.error!.contains("user"))
    let bad = await c.call("bad.run", argumentsJSON: "{}", purpose: .manual)
    XCTAssertFalse(bad.ok); XCTAssertTrue(bad.error!.contains("not a single JSON object"))
  }

  func testScriptIsMutatingUnlessDeclared() async throws {
    let c = try catalog(standardYAML(policy: "").replacingOccurrences(of: "mutating: false", with: "mutating: true"))
    let r = await c.call("echo.run", argumentsJSON: #"{"user":"u","points":1}"#, purpose: .manual)
    XCTAssertFalse(r.ok); XCTAssertTrue(r.policy!.hasPrefix("denied"))
  }
}

final class SearchTests: ToolKitTestCase {
  func testRankingAndPrefer() async throws {
    let specs = [
      ToolSpec(name: "mailpit.get_latest_email", source: "mailpit", kind: .mcp, description: "Fetch the newest email for an address", readOnly: true),
      ToolSpec(name: "shop-api.get_order", source: "shop-api", kind: .openapi, description: "Fetch one order by id", inputSchemaJSON: #"{"properties":{"orderId":{}}}"#, readOnly: true),
      ToolSpec(name: "orders-mcp.get_order", source: "orders-mcp", kind: .mcp, description: "Fetch one order by id from the orders service", readOnly: true),
      ToolSpec(name: "shop-api.add_to_cart", source: "shop-api", kind: .openapi, description: "Add a product to a cart"),
    ]
    let plain = ToolSearch.rank("order", tools: specs, prefer: [], limit: 5).map(\.name)
    XCTAssertEqual(Set(plain.prefix(2)), ["shop-api.get_order", "orders-mcp.get_order"])
    XCTAssertFalse(plain.contains("mailpit.get_latest_email"))
    let boosted = ToolSearch.rank("fetch order", tools: specs, prefer: ["orders-mcp.*"], limit: 1).map(\.name)
    XCTAssertEqual(boosted, ["orders-mcp.get_order"])
    let other = ToolSearch.rank("fetch order", tools: specs, prefer: ["shop-api.*"], limit: 1).map(\.name)
    XCTAssertEqual(other, ["shop-api.get_order"])
    XCTAssertEqual(ToolSearch.rank("cart", tools: specs, prefer: [], limit: 3).first?.name, "shop-api.add_to_cart")
    XCTAssertEqual(ToolSearch.rank("orderId", tools: specs, prefer: [], limit: 3).first?.name, "shop-api.get_order")   // parameter names count
    XCTAssertEqual(ToolSearch.rank("", tools: specs, prefer: ["mailpit.*"], limit: 1).first?.name, "mailpit.get_latest_email")
    XCTAssertTrue(ToolSearch.rank("zzz", tools: specs, prefer: [], limit: 3).isEmpty)
  }

  func testCatalogSearch() async throws {
    let c = try catalog()
    let hits = try await c.search("add item to cart", prefer: [], limit: 3)
    XCTAssertEqual(hits.first?.name, "shop-api.addToCart")
  }
}
