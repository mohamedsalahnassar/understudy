import Foundation
import PlaybookKit
import Testing
import ToolKit
import UnderstudyCore
@testable import Engine

/// A catalogue whose tools are closures. Records every call.
final class FakeCatalog: ToolCatalog, @unchecked Sendable {
  struct Answer { var ok = true; var result: String? = "{}"; var error: String?; var policy: String? }
  private let lock = NSLock()
  private var _calls: [(tool: String, args: String, purpose: ToolCallPurpose)] = []
  var calls: [(tool: String, args: String, purpose: ToolCallPurpose)] { lock.withLock { _calls } }
  private var _traces: [String?] = []
  /// The `traceparent` each call saw, in call order.
  var traces: [String?] { lock.withLock { _traces } }
  var handlers: [String: @Sendable (String) -> Answer]
  init(_ handlers: [String: @Sendable (String) -> Answer] = [:]) { self.handlers = handlers }
  func tools() async throws -> [ToolSpec] { handlers.keys.sorted().map { ToolSpec(name: $0, source: "fake", kind: .script, description: $0) } }
  func search(_ query: String, prefer: [String], limit: Int) async throws -> [ToolSpec] { try await tools() }
  func call(_ tool: String, argumentsJSON: String, purpose: ToolCallPurpose) async -> ToolCallRecord {
    lock.withLock { _calls.append((tool, argumentsJSON, purpose)); _traces.append(ToolTrace.traceparent) }
    let a = handlers[tool].map { $0(argumentsJSON) } ?? Answer(ok: false, result: nil, error: "unknown tool \(tool)")
    return ToolCallRecord(id: UUID().uuidString, tool: tool, purpose: purpose, argumentsJSON: argumentsJSON, resultJSON: a.result, ok: a.ok,
                          error: a.error, policy: a.policy ?? "allowed: test", startedAt: Date(), durationMs: 1)
  }
  func count(_ tool: String) -> Int { calls.filter { $0.tool == tool }.count }
}

private final class Flag: @unchecked Sendable {
  private let lock = NSLock(); private var v = false
  var value: Bool { get { lock.withLock { v } } set { lock.withLock { v = newValue } } }
}

/// A suite folder with playbooks and recipes, run on the simulated device.
final class Suite {
  let bench = Bench()
  var catalog = FakeCatalog()
  var recipes = ""
  var root: URL { bench.root.appendingPathComponent("suite") }
  /// Unique launch arguments keep each test in its own device session.
  let session = UUID().uuidString

  init() { try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }

  func file(_ name: String, _ meta: String, steps: [String], scenario: String = "Main") throws -> Playbook {
    let text = "---\n\(meta)\nlaunch: { args: [\"-session\", \"\(session)\"] }\n---\n# Feature: \(name)\n\n## Scenario: \(scenario)\n\n"
      + steps.map { "* \($0)" }.joined(separator: "\n") + "\n"
    let url = root.appendingPathComponent("\(name).feature.md")
    try text.write(to: url, atomically: true, encoding: .utf8)
    let p = try PlaybookParser.parse(fileAt: url)
    let errors = PlaybookValidator.validate(p)
    #expect(errors.isEmpty, "\(errors)")
    return p
  }

  func access() throws -> ToolAccess {
    ToolAccess(catalog: catalog, recipes: recipes.isEmpty ? [:] : try PrerequisiteRecipes.parse(recipes), suiteRoot: root)
  }

  func run(_ p: Playbook, sink: RunEventSink? = nil, catalogue: Bool = true, _ tweak: (inout RunRequest) -> Void = { _ in }) async throws -> RunResult {
    var r = RunRequest(playbookPath: p.path, policy: .offline, outputRoot: bench.root.appendingPathComponent("runs").path,
                       memoryRoot: bench.root.appendingPathComponent("memory").path)
    tweak(&r)
    let tools = catalogue ? try access() : ToolAccess(problem: "no .suite/tools.yaml", recipes: try access().recipes, suiteRoot: root)
    return try await Runner(device: bench.device, lanes: bench.lanes, memory: DecisionMemory(root: bench.root.appendingPathComponent("memory"), playbookId: p.meta.id),
                            sink: sink, secrets: bench.secrets, timing: bench.timing, tools: tools).run(p, request: r)
  }

  static let app = "id: shop.%@\napp: { ios: org.wdiodemoapp }"
  static func meta(_ id: String, _ rest: String = "") -> String { String(format: app, id) + (rest.isEmpty ? "" : "\n" + rest) }
}

private func json(_ s: String) -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:] }

@Suite struct PrerequisitePlannerTests {
  static let loginRecipe = """
  user.logged_in:
    probe: { tool: api.get_session, expect: { "$.logged_in": true } }
    satisfy:
      - { tool: api.create_user, args: { role: "{{args.role}}" }, capture: { token: "$.token" } }
      - { open_url: "shop://session?token={{captured.token}}" }
  cart.items:
    probe: { tool: api.get_cart, expect: { "$.count": "{{value}}" } }
  """

  @Test func probeThenToolFastPathThenCached() async throws {
    let s = Suite(), loggedIn = Flag()
    s.recipes = Self.loginRecipe
    s.catalog.handlers = [
      "api.get_session": { _ in .init(result: loggedIn.value ? #"{"logged_in":true}"# : #"{"logged_in":false}"#) },
      "api.create_user": { args in loggedIn.value = true; return .init(result: #"{"token":"tok-\#(json(args)["role"] as? String ?? "?")"}"#) },
      "api.get_cart": { _ in .init(result: #"{"count":1}"#) },
    ]
    let p = try s.file("checkout", Suite.meta("checkout", "requires: [\"user.logged_in(role=retail)\", \"cart.items == 1\"]"),
                       steps: ["Given the app is launched", "Then I should see \"WEBDRIVER\""])
    let rec = Recorder()
    let r = try await s.run(p, sink: rec)
    #expect(r.status == .passed, "\(String(describing: r.blocked)) \(r.scenarios.flatMap(\.steps).compactMap(\.message))")
    let items = try #require(r.plan?.items)
    #expect(items.map(\.strategy) == [.tool, .probe])
    #expect(items.allSatisfy { $0.satisfied == true })
    #expect(s.bench.device.openedURLs == ["shop://session?token=tok-retail"])
    #expect(s.catalog.calls.first?.purpose == .probe)
    #expect(s.catalog.calls.map(\.tool) == ["api.get_session", "api.create_user", "api.get_session", "api.get_cart"])
    #expect(s.bench.device.launchArguments.first == ["-session", s.session])
    // The plan is printed before the first step: once as intended, once as done.
    let plans = rec.events.compactMap { if case let .plan(p) = $0 { return p } else { return nil } }
    #expect(plans.count == 2 && plans[0].items.allSatisfy { $0.satisfied == nil })
    let firstStep = rec.events.firstIndex { if case .stepStarted = $0 { return true } else { return false } }!
    let planAt = rec.events.firstIndex { if case .plan = $0 { return true } else { return false } }!
    #expect(planAt < firstStep)
    #expect(EventFormat.plan(r.plan!)!.contains("✓ user.logged_in(role=retail)  ← tool:"))

    // Same device session: both are cached now.
    let again = try await s.run(p)
    #expect(again.plan?.items.map(\.strategy) == [.cached, .cached])
    #expect(s.catalog.calls.suffix(2).map(\.tool) == ["api.get_session", "api.get_cart"], "cached facts with a probe are confirmed by it")
    #expect(s.catalog.calls.count == 6)

    // The app forgot the login (a relaunch elsewhere): the probe disagrees, so the fast path runs again.
    loggedIn.value = false
    let third = try await s.run(p)
    #expect(third.status == .passed)
    #expect(third.plan?.items.first?.strategy == .tool)
    #expect(s.catalog.count("api.create_user") == 2)
  }

  @Test func assumedFactsAreCachedAndNeverProbedOrSatisfied() async throws {
    let s = Suite()
    s.recipes = Self.loginRecipe
    s.catalog.handlers = ["api.get_session": { _ in .init(result: #"{"logged_in":false}"#) }, "api.create_user": { _ in .init(result: #"{"token":"t"}"#) }]
    _ = try s.file("login", Suite.meta("login", "provides: [\"logged-in\"]"), steps: ["Then I should see \"nothing like this\""])
    let p = try s.file("home", Suite.meta("home", "requires: [\"logged-in\", \"user.logged_in(role=retail)\"]"),
                       steps: ["Then I should see \"WEBDRIVER\""])
    let r = try await s.run(p) { $0.assumedPredicates = ["logged-in", "user.logged_in"] }
    #expect(r.status == .passed, "\(String(describing: r.blocked))")
    let items = try #require(r.plan?.items)
    #expect(items.map(\.strategy) == [.cached, .cached] && items.allSatisfy { $0.satisfied == true && $0.detail == "assumed by --assume" })
    #expect(s.catalog.calls.isEmpty, "an assumed fact is neither probed nor satisfied")
    #expect(s.bench.device.launches == 1, "no provider playbook ran")
  }

  @Test func assumingOnePredicateLeavesOthersToThePlanner() async throws {
    let s = Suite()
    s.recipes = Self.loginRecipe
    s.catalog.handlers = ["api.get_cart": { _ in .init(result: #"{"count":1}"#) }]
    let p = try s.file("cart", Suite.meta("cart", "requires: [\"user.logged_in(role=retail)\", \"cart.items == 1\"]"), steps: ["Then I should see \"WEBDRIVER\""])
    let r = try await s.run(p) { $0.assumedPredicates = ["user.logged_in(role=retail)"] }
    #expect(r.plan?.items.map(\.strategy) == [.cached, .probe])
    #expect(s.catalog.calls.map(\.tool) == ["api.get_cart"])
    // An assumption with another argument does not cover it.
    let q = try s.file("cart2", Suite.meta("cart2", "requires: [\"user.logged_in(role=admin)\"]"), steps: ["Then I should see \"WEBDRIVER\""])
    let r2 = try await s.run(q) { $0.assumedPredicates = ["user.logged_in(role=retail)"] }
    #expect(r2.plan?.items.first?.strategy != .cached || r2.plan?.items.first?.detail != "assumed by --assume")
  }

  @Test func providerPlaybookRunsFirstAndAppMapRoutes() async throws {
    let s = Suite()
    // Provides the login, with the UI.
    _ = try s.file("login", Suite.meta("login", "provides: [\"user.logged_in(role=retail)\"]"),
                   steps: ["Given the app is launched", "When I tap \"Login\"", "Then I should see \"Login / Sign up Form\""])
    let p = try s.file("profile", Suite.meta("profile", "requires: [\"user.logged_in(role=retail)\"]"),
                       steps: ["Then I should see \"Login / Sign up Form\""])
    let r = try await s.run(p)
    #expect(r.status == .passed, "\(String(describing: r.blocked)) \(r.scenarios.flatMap(\.steps).compactMap(\.message))")
    let item = try #require(r.plan?.items.first)
    #expect(item.strategy == .playbook && item.detail.contains("shop.login") && item.detail.contains("passed"))
    #expect(s.bench.device.launches == 2, "the dependent keeps the provider's state: no second relaunch")

    // The provider's run recorded Home → Login in the App Map: a `screen ==` requirement can be routed.
    let nav = try s.file("nav", Suite.meta("nav", "requires: [\"screen == Login / Sign up Form\"]"), steps: ["Then I should see \"Login / Sign up Form\""])
    let n = try await s.run(nav)
    #expect(n.status == .passed, "\(String(describing: n.blocked)) \(n.plan?.items.map(\.detail) ?? [])")
    #expect(n.plan?.items.first?.strategy == .appMap, "\(n.plan?.items.first?.detail ?? "")")
    #expect(n.plan?.items.first?.detail.contains("route:") == true)
  }

  @Test func unmetBlocksTheRunAndTeardownStillRuns() async throws {
    let s = Suite()
    s.catalog.handlers = ["api.cleanup": { _ in .init(result: "{}") }]
    let p = try s.file("needy", Suite.meta("needy", """
    requires: ["wallet.funded"]
    data: { tag: t1 }
    teardown:
      - { tool: api.cleanup, args: { tag: "{{data.tag}}" } }
      - { tool: api.cleanup, args: { order: "{{captured.order}}" }, when: captured.order }
    """), steps: ["Given the app is launched", "Then I should see \"WEBDRIVER\""])
    let r = try await s.run(p)
    #expect(r.status == .skipped)
    #expect(r.blocked?.kind == .prerequisite && r.blocked?.predicate == "wallet.funded")
    #expect(r.plan?.items.first?.strategy == .unmet && r.plan?.items.first?.satisfied == false)
    #expect(r.scenarios[0].steps.allSatisfy { $0.status == .skipped })
    #expect(r.teardownCalls?.count == 1, "the second entry's `when` value is empty")
    #expect(r.teardownCalls?.first?.argumentsJSON == #"{"tag":"t1"}"#)
    #expect(RunSession.exitCode(r.status) == 4)
    #expect(JUnitText.of(r, s).contains("<skipped message=\"blocked: "))
  }

  @Test func failedProviderBlocksTheDependent() async throws {
    let s = Suite()
    _ = try s.file("login", Suite.meta("login", "provides: [\"user.logged_in\"]"),
                   steps: ["Given the app is launched", "Then I should see \"Nothing like this\""])
    let p = try s.file("dependent", Suite.meta("dependent", "requires: [\"user.logged_in\"]"), steps: ["Then I should see \"WEBDRIVER\""])
    let r = try await s.run(p)
    #expect(r.status == .skipped, "blocked, not failed")
    #expect(r.blocked?.kind == .prerequisite)
    #expect(r.plan?.items.first?.strategy == .playbook && r.plan?.items.first?.error?.contains("did not pass") == true)
  }

  @Test func environmentDownWhileSatisfyingBlocksAsEnvironment() async throws {
    let s = Suite()
    s.recipes = Self.loginRecipe
    s.catalog.handlers = ["api.get_session": { _ in .init(ok: false, result: nil, error: "environment: connection refused") },
                          "api.create_user": { _ in .init(ok: false, result: nil, error: "environment: connection refused") }]
    let p = try s.file("c", Suite.meta("c", "requires: [\"user.logged_in(role=retail)\"]"), steps: ["Then I should see \"WEBDRIVER\""])
    let r = try await s.run(p)
    #expect(r.blocked?.kind == .environment && r.status == .skipped)
    // Without a catalogue at all, the same is an environment problem too.
    let none = try await s.run(p, catalogue: false)
    #expect(none.blocked?.kind == .environment && none.blocked?.message.contains("no tool catalogue") == true)
  }

  static let orderCheck = """
  assertions:
    in-backend:
      tool: api.get_order
      args: { id: "{{captured.order}}" }
      expect: { "$.status": "PAID", "$.lines[0].sku": "{{data.sku}}", "$.lines[0].qty": 1 }
      retry: { every: 50ms, for: 300ms }
  data: { sku: MUG }
  teardown:
    - { tool: api.cancel, args: { id: "{{captured.order}}" }, when: captured.order }
  """
  static let orderSteps = ["Given the app is launched", "When I tap \"Login\"", "And I enter \"A-55554444\" into the \"input-email\" field",
                           "Then I see the order number like `A-12345678`, captured as order", "And the backend has it [in-backend]"]

  @Test func captureAndTypedCheckPass() async throws {
    let s = Suite(), calls = Flag()
    s.catalog.handlers = [
      // Eventually consistent: the first answer is a 404.
      "api.get_order": { args in
        defer { calls.value = true }
        guard calls.value else { return .init(ok: false, result: #"{"error":"not found"}"#, error: "HTTP 404") }
        return .init(result: #"{"content":[{"type":"text","text":"{\"id\":\"\#(json(args)["id"] ?? "")\",\"status\":\"PAID\",\"lines\":[{\"sku\":\"MUG\",\"qty\":1}]}"}]}"#)
      },
      "api.cancel": { _ in .init(result: "{}") },
    ]
    let p = try s.file("order", Suite.meta("order", Self.orderCheck), steps: Self.orderSteps)
    let r = try await s.run(p)
    #expect(r.status == .passed, "\(r.scenarios.flatMap(\.steps).compactMap(\.message))")
    let steps = r.scenarios[0].steps
    #expect(steps[3].message?.contains("captured order = A-55554444") == true)
    #expect(steps[4].toolCalls?.count == 2 && steps[4].resolvedBy == "tool: api.get_order")
    #expect(s.catalog.calls.first { $0.tool == "api.get_order" }?.args == #"{"id":"A-55554444"}"#)
    #expect(r.teardownCalls?.map(\.tool) == ["api.cancel"])
    #expect(r.teardownCalls?.first?.argumentsJSON == #"{"id":"A-55554444"}"#)
  }

  @Test func eachStepGetsItsOwnTraceparent() async throws {
    let s = Suite()
    s.catalog.handlers = ["api.get_order": { _ in .init(ok: false, result: #"{"error":"not found"}"#, error: "HTTP 404") },
                          "api.cancel": { _ in .init(result: "{}") }]
    _ = try await s.run(try s.file("order", Suite.meta("order", Self.orderCheck), steps: Self.orderSteps))
    let traces = s.catalog.traces.map { $0 ?? "" }
    let shape = try NSRegularExpression(pattern: "^00-[0-9a-f]{32}-[0-9a-f]{16}-01$")
    #expect(traces.count >= 3 && traces.allSatisfy { shape.firstMatch(in: $0, range: NSRange(location: 0, length: $0.utf16.count)) != nil }, "\(traces)")
    let checks = zip(s.catalog.calls, traces).filter { $0.0.tool == "api.get_order" }.map(\.1)
    #expect(Set(checks).count == 1, "a check's retries share the step's span")
    let teardown = zip(s.catalog.calls, traces).first { $0.0.tool == "api.cancel" }?.1
    #expect(teardown != nil && teardown != checks.first, "teardown has a span of its own")
    #expect(Set(traces.map { $0.split(separator: "-")[1] }).count == 1, "one trace id for the run")
  }

  @Test func notFoundForTheWholeWindowFailsAsRegression() async throws {
    let s = Suite()
    s.catalog.handlers = ["api.get_order": { _ in .init(ok: false, result: #"{"error":"not found"}"#, error: "HTTP 404") },
                          "api.cancel": { _ in .init(result: "{}") }]
    let p = try s.file("order", Suite.meta("order", Self.orderCheck), steps: Self.orderSteps)
    let r = try await s.run(p)
    #expect(r.status == .failed)
    let step = r.scenarios[0].steps[4]
    #expect(step.status == .failed && step.deviation == .assertionFailed && step.change?.kind == .regression)
    #expect((step.toolCalls?.count ?? 0) >= 2, "retried for the window")
    #expect(r.proposals == nil, "a failed check is never healed")
    #expect(r.teardownCalls?.count == 1, "teardown runs after a fail")
    #expect(RunSession.exitCode(r.status) == 1)
  }

  @Test func wrongValueFails() async throws {
    let s = Suite()
    s.catalog.handlers = ["api.get_order": { _ in .init(result: #"{"status":"PENDING","lines":[{"sku":"MUG","qty":1}]}"#) },
                          "api.cancel": { _ in .init(result: "{}") }]
    let r = try await s.run(try s.file("order", Suite.meta("order", Self.orderCheck), steps: Self.orderSteps))
    #expect(r.status == .failed)
    #expect(r.scenarios[0].steps[4].message?.contains(#"$.status is "PENDING", expected "PAID""#) == true)
  }

  @Test func serviceUnavailableForTheWholeWindowBlocks() async throws {
    let s = Suite()
    s.catalog.handlers = ["api.get_order": { _ in .init(ok: false, result: nil, error: "environment: HTTP 503") },
                          "api.cancel": { _ in .init(result: "{}") }]
    let r = try await s.run(try s.file("order", Suite.meta("order", Self.orderCheck), steps: Self.orderSteps))
    #expect(r.status == .skipped)
    #expect(r.blocked?.kind == .environment && r.blocked?.tool == "api.get_order")
    #expect(r.scenarios[0].steps[4].status == .skipped)
    #expect(r.teardownCalls?.count == 1)
    #expect(RunSession.exitCode(r.status) == 4)
  }

  @Test func advisoryJudgeNeverFails() async throws {
    let s = Suite()
    s.bench.lanes.judge = StubJudge(passes: false)
    let p = try s.file("judge", Suite.meta("judge", """
    assertions:
      no-errors: { judge: "No error banner is visible.", advisory: true }
      strict-claim: { judge: "No error banner is visible." }
    """), steps: ["Given the app is launched", "Then I should see \"WEBDRIVER\"", "And no errors show [no-errors]"])
    let r = try await s.run(p)
    #expect(r.status == .passed)
    #expect(r.warnings?.contains { $0.contains("advisory check [no-errors]") } == true)
    #expect(r.scenarios[0].steps[2].lane == .judge)

    let strict = try s.file("judge2", Suite.meta("judge2", """
    assertions:
      strict-claim: { judge: "No error banner is visible." }
    """), steps: ["Given the app is launched", "Then I should see \"WEBDRIVER\"", "And no errors show [strict-claim]"])
    #expect(try await s.run(strict).status == .failed)
  }

  @Test func setupFailureBlocksAndSkipsTheBody() async throws {
    let s = Suite()
    s.catalog.handlers = ["api.seed": { _ in .init(ok: false, result: nil, error: "HTTP 400") }, "api.cleanup": { _ in .init() }]
    let p = try s.file("seeded", Suite.meta("seeded", """
    setup: [{ tool: api.seed }]
    teardown: [{ tool: api.cleanup }]
    """), steps: ["Given the app is launched", "Then I should see \"WEBDRIVER\""])
    let r = try await s.run(p)
    #expect(r.blocked?.kind == .prerequisite && r.setupCalls?.count == 1 && r.teardownCalls?.count == 1)
    #expect(r.scenarios[0].steps.allSatisfy { $0.status == .skipped })
  }

  @Test func invalidatesAndProvidesUpdateTheSession() async throws {
    let s = Suite(), count = Flag()
    s.recipes = "cart.items:\n  probe: { tool: api.get_cart, expect: { \"$.count\": \"{{value}}\" } }\n"
    s.catalog.handlers = ["api.get_cart": { _ in count.value = true; return .init(result: #"{"count":1}"#) }]
    let buy = try s.file("buy", Suite.meta("buy", "requires: [\"cart.items == 1\"]\ninvalidates: [cart.has_items]\nprovides: [\"order.placed\"]"),
                         steps: ["Given the app is launched", "Then I should see \"WEBDRIVER\""])
    _ = try await s.run(buy)
    let first = s.catalog.count("api.get_cart")
    let again = try await s.run(buy)
    #expect(again.plan?.items.first?.strategy == .probe, "the checkout invalidated cart facts, so the cache can't answer")
    #expect(s.catalog.count("api.get_cart") == first + 1)
    let needsOrder = try s.file("after", Suite.meta("after", "requires: [\"order.placed\"]"), steps: ["Then I should see \"WEBDRIVER\""])
    #expect(try await s.run(needsOrder).plan?.items.first?.strategy == .cached)
    // A test that says nothing about the order ran in between: nobody knows any more.
    _ = try await s.run(try s.file("other", Suite.meta("other", ""), steps: ["Then I should see \"WEBDRIVER\""]))
    #expect(try await s.run(needsOrder).plan?.items.first?.strategy != .cached)
  }

  @Test func aRememberedFactTheAppForgotIsMadeTrueAgain() async throws {
    let s = Suite()
    _ = try s.file("form", Suite.meta("form", "provides: [form-open]"),
                   steps: ["Given the app is launched", "When I tap the \"Login\" tab", "Then I should see \"Login / Sign up Form\""])
    let needs = try s.file("needs", Suite.meta("needs", "requires: [form-open]"),
                           steps: ["Given the app is launched", "Then I should see \"Login / Sign up Form\""])
    #expect(try await s.run(needs).status == .passed)
    // The restart brought the app back to its first screen, so the remembered fact is wrong now.
    let again = try await s.run(needs)
    #expect(again.status == .passed && again.plan?.items.first?.strategy == .playbook)
    #expect(again.warnings?.contains { $0.contains("had forgotten form-open") } == true)
    // A test that is really wrong still fails, and only its first step gets a second try.
    let wrong = try s.file("wrong", Suite.meta("wrong", "requires: [form-open]"),
                           steps: ["Given the app is launched", "Then I should see \"Nothing like this\""])
    #expect(try await s.run(wrong).status == .failed)
    _ = try await s.run(needs)
    let late = try s.file("late", Suite.meta("late", "requires: [form-open]"),
                          steps: ["Given the app is launched", "Then I should see \"WEBDRIVER\"", "And I should see \"Login / Sign up Form\""])
    let r = try await s.run(late)
    #expect(r.status == .failed && r.plan?.items.first?.strategy == .cached, "a check has passed already, so nothing is repeated")
  }

  @Test func exitCodePrecedence() {
    #expect(RunSession.exitCode(.skipped) == 4)
    let order: [Int32] = [0, 3, 4, 1, 2]
    for (i, a) in order.enumerated() { for b in order[i...] { #expect(RunSession.worse(a, b) == b && RunSession.worse(b, a) == b) } }
  }

  @Test func argumentsAndExpectations() {
    #expect(ToolJSON.arguments(["n": "2", "s": "02", "b": "true", "o": #"{"a":1}"#, "t": "x"], schema: nil)
            == #"{"b":true,"n":2,"o":{"a":1},"s":"02","t":"x"}"#)
    #expect(ToolJSON.arguments(["n": "2"], schema: #"{"properties":{"n":{"type":"string"}}}"#) == #"{"n":"2"}"#)
    #expect(ToolJSON.mismatches(["$.count": "\"1\""], in: #"{"count":1}"#).isEmpty)
    #expect(ToolJSON.mismatches(["$.count": "\"2\""], in: #"{"count":3}"#, op: ">=", opPaths: ["$.count"]).isEmpty)
    #expect(!ToolJSON.mismatches(["$.a": "true"], in: #"{"a":false}"#).isEmpty)
    var scope = ToolScope(data: ["sku": "X"], captured: ["id": "7"], examples: ["total": "$1"])
    scope.args = ["role": "retail"]; scope.value = "3"
    #expect(scope.fill("{{data.sku}} {{captured.id}} <total> {{args.role}} {{value}} {{captured.none}}") == "X 7 $1 retail 3 {{captured.none}}")
    #expect(scope.isSet("captured.id") && !scope.isSet("captured.none") && scope.isSet("{{captured.id}}"))
  }
}

/// The JUnit report of a run, as written to its folder.
enum JUnitText {
  static func of(_ r: RunResult, _ s: Suite) -> String {
    (try? String(contentsOf: s.bench.dir(r).appendingPathComponent("junit.xml"), encoding: .utf8)) ?? ""
  }
}

@Suite struct SecretURLTests {
  @Test func envReferencesResolve() throws {
    let name = "T21_FAKE_\(UUID().uuidString.prefix(8).replacingOccurrences(of: "-", with: ""))"
    setenv(name, "FAKE-SECRET-7f3a", 1)
    defer { unsetenv(name) }
    let r = SecretResolver(useKeychain: false)
    #expect(try r.resolve(reference: "secret://env/\(name)") == "FAKE-SECRET-7f3a")
    #expect(throws: UnderstudyError.self) { try r.resolve(reference: "secret://env/\(name)_MISSING") }
    #expect(throws: UnderstudyError.self) { try r.resolve(reference: "secret://op/vault/item/field") }
  }
}
