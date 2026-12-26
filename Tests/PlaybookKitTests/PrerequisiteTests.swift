import Foundation
import Testing
import UnderstudyCore
@testable import PlaybookKit

private let checkout = """
---
id: shop.checkout
app: { ios: com.example.shop }
requires:
  - user.logged_in(role=retail)
  - cart.items == 1
  - cart.item.sku == "<sku>"
provides: ["order.placed(id={{captured.order_id}})", "cart.items == 0"]
invalidates: [cart.has_items]
env: local
setup:
  - tool: shop-api.reset_cart
    args: { user: "{{data.user}}" }
teardown:
  - tool: shop-api.cancel_order
    args: { order_id: "{{captured.order_id}}" }
    when: captured.order_id
tools: { prefer: [shop-api.*, orders-mcp.get_order], strict: false }
launch: { args: [-api, "http://127.0.0.1:8790"], env: { SHOP_DEBUG: "1" } }
assertions:
  order-in-backend:
    tool: orders-mcp.get_order
    args: { order_id: "{{captured.order_id}}" }
    expect: { "$.status": "PAID", "$.lines[0].sku": "<sku>", "$.lines[0].qty": 1 }
    retry: { every: 2s, for: 30s }
  no-error-toasts:
    judge: "No error banner is visible."
    advisory: true
data:
  user: shopper
---
# Feature: Checkout

## Scenario Outline: Buy one item

* Given I am on the cart
* Then I see the **Order number** like `A-12345678`, captured as order_id
* And the backend confirms the order [order-in-backend]
* And the screen shows no errors [no-error-toasts]

### Examples:

  | sku    |
  | ------ |
  | SKU-01 |
"""

@Suite struct PrerequisiteFrontMatterTests {
  @Test func parsesPrerequisiteKeys() throws {
    let p = try PlaybookParser.parse(text: checkout, path: "checkout.feature.md")
    #expect(PlaybookValidator.validate(p).isEmpty)
    let m = p.meta
    #expect(m.invalidates == ["cart.has_items"])
    #expect(m.env == "local")
    #expect(m.setup?.first?.tool == "shop-api.reset_cart")
    #expect(m.setup?.first?.args == ["user": "{{data.user}}"])
    #expect(m.teardown?.first?.when == "captured.order_id")
    #expect(m.toolsPrefer == ["shop-api.*", "orders-mcp.get_order"])
    #expect(m.toolsStrict == false)
    #expect(m.launchArguments == ["-api", "http://127.0.0.1:8790"])
    #expect(m.launchEnvironment == ["SHOP_DEBUG": "1"])
    let a = try #require(m.assertions?["order-in-backend"])
    #expect(a.tool == "orders-mcp.get_order")
    #expect(a.expect == ["$.status": "\"PAID\"", "$.lines[0].sku": "\"<sku>\"", "$.lines[0].qty": "1"])
    #expect(a.retryEverySeconds == 2 && a.retryForSeconds == 30)
    #expect(m.assertions?["no-error-toasts"]?.advisory == true)
    #expect(m.extra["setup"] == nil && m.extra["launch"] == nil && m.extra["tools"] == nil)
    #expect(p.scenarios.first?.examples == ["sku": "SKU-01"])
  }

  @Test func roundTripsThroughTheWriter() throws {
    let p = try PlaybookParser.parse(text: checkout, path: "checkout.feature.md")
    let rendered = FrontMatter.render(p.meta)
    let again = try PlaybookParser.parse(text: rendered + "# Feature: X\n\n## Scenario: S\n\n* Then it works\n", path: "x.feature.md")
    var a = p.meta, b = again.meta
    a.notes = nil; b.notes = nil
    #expect(a == b)
  }

  @Test func refusesUnknownCheckIdsAndBadEntries() throws {
    let bad = checkout.replacingOccurrences(of: "[order-in-backend]", with: "[order-in-backnd]")
    let p = try PlaybookParser.parse(text: bad, path: "c.feature.md")
    #expect(PlaybookValidator.validate(p).contains { $0.contains("`[order-in-backnd]`") })
    #expect(throws: UnderstudyError.self) {
      try PlaybookParser.parse(text: checkout.replacingOccurrences(of: "  - tool: shop-api.reset_cart", with: "  - device: set_permission"), path: "c.feature.md")
    }
    #expect(throws: UnderstudyError.self) {
      try PlaybookParser.parse(text: checkout.replacingOccurrences(of: "every: 2s", with: "every: soon"), path: "c.feature.md")
    }
  }

  @Test func warnsAboutToolsTheCatalogueLacks() throws {
    let p = try PlaybookParser.parse(text: checkout, path: "checkout.feature.md")
    #expect(PlaybookValidator.warnings(p, knownTools: nil).isEmpty)
    let w = PlaybookValidator.warnings(p, knownTools: ["shop-api.reset_cart", "shop-api.cancel_order"])
    #expect(w.count == 1 && w[0].contains("orders-mcp.get_order"))
  }
}

@Suite struct PredicateTests {
  @Test func parsesTheFourShapes() throws {
    let a = try PredicateParser.parse("user.logged_in(role=retail)")
    #expect(a.name == "user.logged_in" && a.args == ["role": "retail"] && a.op == nil)
    let b = try PredicateParser.parse("cart.items == 1")
    #expect(b.name == "cart.items" && b.op == "==" && b.value == "1")
    let c = try PredicateParser.parse(#"cart.item.sku == "SKU 1""#)
    #expect(c.value == "SKU 1")
    let d = try PredicateParser.parse("screen == Settings")
    #expect(d.name == "screen" && d.value == "Settings")
    let e = try PredicateParser.parse("cart.has_items")
    #expect(e.name == "cart.has_items" && e.op == nil && e.args.isEmpty)
    // Bare names (playbooks/fixture: `requires: [logged-in]`).
    let g = try PredicateParser.parse("logged-in")
    #expect(g.name == "logged-in" && g.op == nil)
    #expect(try PredicateParser.parse("logged-in == true").value == "true")
    let f = try PredicateParser.parse("order.placed(id={{captured.order_id}}, kind='a,b') >= 2")
    #expect(f.args == ["id": "{{captured.order_id}}", "kind": "a,b"] && f.op == ">=" && f.value == "2")
    for bad in ["", "== 1", "cart.items ==", "cart.items ~ 2", "x(role", "logged-", "-x"] {
      #expect(throws: UnderstudyError.self) { try PredicateParser.parse(bad) }
    }
  }

  @Test func stepAnnotations() {
    let c = StepAnnotations.check(in: "the backend confirms the order [order-in-backend]")
    #expect(c?.body == "the backend confirms the order" && c?.id == "order-in-backend")
    #expect(StepAnnotations.check(in: "I tap [OK](x)") == nil)
    let cap = StepAnnotations.capture(in: "I see an **Order number** like `A-12345678`, captured as order_id")
    #expect(cap?.name == "order_id" && cap?.example == "A-12345678" && cap?.body == "I see an **Order number** like `A-12345678`")
    #expect(StepAnnotations.pattern(like: "A-12345678") == "[A-Z]-[0-9]{8}")
  }

  @Test func jsonPathSubset() throws {
    let json = try JSONSerialization.jsonObject(with: Data(#"{"status":"PAID","lines":[{"sku":"X","qty":1}],"a":{"b c":true}}"#.utf8))
    #expect(JSONPathLite.value(at: "$.status", in: json) as? String == "PAID")
    #expect(JSONPathLite.value(at: "$.lines[0].sku", in: json) as? String == "X")
    #expect(JSONPathLite.value(at: "$.lines[0].qty", in: json) as? Int == 1)
    #expect(JSONPathLite.value(at: #"$.a["b c"]"#, in: json) as? Bool == true)
    #expect(JSONPathLite.value(at: "$.lines[3]", in: json) == nil)
    #expect(JSONPathLite.parse("status") == nil)
  }
}

/// Every playbook in the repository still validates with the prerequisite keys and predicate syntax
/// (a stricter predicate parser once refused `requires: [logged-in]` in playbooks/fixture).
@Suite struct RepositoryPlaybookTests {
  @Test func everyPlaybookValidates() throws {
    let root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("playbooks")
    let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
      .filter { $0.lastPathComponent.hasSuffix(".feature.md") && !$0.path.contains("/.") }
    #expect(files.count > 20)
    for f in files {
      let p = try PlaybookParser.parse(fileAt: f)
      #expect(PlaybookValidator.validate(p) == [], "\(f.path.replacingOccurrences(of: root.path, with: "playbooks"))")
    }
  }
}
