import Foundation
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct SecretTests {
  static let secret = "S3cret\"pa/ss!"
  static let steps = Array(Bench.login[0..<3]) + ["I enter \"${password}\" into the \"input-password\" field", "I tap \"button-LOGIN\""]
  func bench() -> Bench {
    let b = Bench()
    b.secrets = SecretResolver(overrides: [SecretResolver.envName(for: "wdio-password"): Self.secret], useKeychain: false)
    return b
  }

  @Test func secretIsTypedButNeverWritten() async throws {
    let b = bench(), rec = Recorder()
    let p = Bench.playbook(when: Self.steps, data: ["password": "secret:wdio-password"])
    let r = try await b.run(p, sink: rec)
    #expect(r.status == .passed, "\(r.scenarios[0].steps.compactMap(\.message))")
    #expect(b.device.performed.contains { if case .typeText(_, Self.secret) = $0 { return true }; return false })
    #expect(r.scenarios[0].steps[3].text.contains("••••"))
    let again = try await b.run(p)
    #expect((again.status, again.memoryHits) == (.passed, 5))
    let disk = b.everythingWritten()
    for form in [Self.secret, "S3cret", "pa/ss!"] { #expect(!disk.contains(form)) }
    #expect(!"\(rec.events)".contains("S3cret"))
  }

  @Test func secretShownOnScreenIsMaskedInEvidenceAndHiddenFromModels() async throws {
    let b = bench()
    let tree = StubTree { ctx in
      .act([PlannedAction(kind: .type, ref: ctx.tree.elements.first { $0.identifier == "input-email" }?.ref, text: "the user name")]) }
    let judge = StubJudge(passes: true)
    b.lanes.tree = tree; b.lanes.judge = judge
    let p = Bench.playbook(when: ["I tap \"Login\"", "put <user> in the first box"], then: ["I should not see \"nothing\"", "the form should look complete"],
                           data: ["user": "secret:wdio-password"])
    let r = try await b.run(p)
    #expect(r.status == .passed, "\(r.scenarios[0].steps.compactMap(\.message))")
    #expect(b.device.performed.contains { if case .typeText(_, Self.secret) = $0 { return true }; return false }, "the mangled token is repaired")
    #expect(!b.everythingWritten().contains("S3cret"))
    #expect(!"\(tree.seen) \(judge.seen)".contains("S3cret"))
    #expect(judge.seen.contains { $0.1.elements.contains { $0.value == "${user}" } })
  }

  @Test func missingSecretStopsBeforeTheDevice() async throws {
    let b = Bench()
    await #expect(throws: UnderstudyError.self) { try await b.run(Bench.playbook(when: Self.steps, data: ["password": "secret:wdio-password"])) }
    #expect(b.device.launches == 0)
    // Declared but unused: nobody needs it.
    #expect(try await b.run(Bench.playbook(data: ["password": "secret:wdio-password"])).status == .passed)
  }

  @Test func templateRendering() throws {
    let d = TemplateData(plain: ["a": "${b}", "name": "Ann"], secrets: ["b": "hunter2"])
    #expect(d.engineText("<name> ${b} <unknown>") == "Ann ${b} <unknown>")
    #expect(d.displayText("<name> <b>") == "Ann ••••")
    #expect(d.mask("pw is hunter2") == "pw is ••••")
    #expect(d.reveal("x ${b}") == "x hunter2")
    #expect(SecretResolver.name(ofReference: "secret:keychain/wdio-password") == "wdio-password")
    #expect(SecretResolver.envName(for: "wdio-password").hasSuffix("_SECRET_WDIO_PASSWORD"))
  }

  @Test func overridingASecretKeepsItSecret() throws {
    let d = try TemplateData(meta: ["p": "secret:x"], overrides: ["p": "plain"], usedIn: ["<p>"], resolver: SecretResolver(useKeychain: false))
    #expect(d.displayText("<p>") == "••••")
  }
}

@Suite struct MemoryTests {
  @Test func renamedElementIsForgottenAndResolvedAgain() async throws {
    let b = Bench()
    let steps = Array(Bench.login.dropLast()) + ["I tap \"LOGIN\""]
    _ = try await b.run(Bench.playbook(when: steps))
    var o = SimulatedDevice.Options(); o.loginButtonId = "button-submit"
    b.device = SimulatedDevice(options: o)
    let r = try await b.run(Bench.playbook(when: steps))
    #expect(r.status == .passed, "\(r.scenarios[0].steps.compactMap(\.message))")
    #expect(r.scenarios[0].steps[4].lane == .heuristic)
  }

  @Test func changedDataDoesNotReplayTheOldValue() async throws {
    let b = Bench()
    var steps = Bench.login; steps[2] = "I enter \"<user>\" into the \"input-email\" field"
    let p = Bench.playbook(when: steps, data: ["user": "one@example.com"])
    _ = try await b.run(p)
    _ = try await b.run(p) { $0.data = ["user": "two@example.com"] }
    #expect(b.device.performed.contains { if case .typeText(_, "two@example.com") = $0 { return true }; return false })
  }

  @Test func modelChoicesFromAFailedScenarioAreNotKept() async throws {
    let b = Bench()
    b.lanes.tree = StubTree { _ in .act([PlannedAction(kind: .tap, label: "Forms")]) }       // plausible, but wrong
    let r = try await b.run(Bench.playbook(when: ["open the login page"], then: ["I should see \"input-email\""]))
    #expect(r.status == .failed)
    #expect(b.memory.count == 0)
  }

  @Test func entriesThatKeepFailingAreNoLongerReplayed() async throws {
    let b = Bench()
    let p = Bench.playbook(when: ["I tap \"Login\""], then: ["I should see \"input-email\""])
    _ = try await b.run(p)
    let k = MemoryKey(playbookId: "wdio.login", platform: .ios, scenario: "Login", step: "I tap \"Login\"", signature: b.memory.all[0].signature)
    try b.memory.settle(used: [k], passed: false)
    #expect(b.memory.all[0].strikes == 1)
    try b.memory.settle(used: [k], passed: true)
    #expect(b.memory.all[0].strikes == 0)
    try b.memory.settle(used: [k], passed: false); try b.memory.settle(used: [k], passed: false)
    // Kept to compare with: what comes instead must be a proposal, not a silent change.
    #expect(b.memory.all.map(\.isRetired) == [true])
    let r = try await b.run(p)
    #expect((r.status, r.memoryHits, r.scenarios[0].steps[0].lane) == (.passed, 0, .heuristic))
    #expect(r.proposals == nil, "the same decision again is no change")
    #expect(try await b.run(p).memoryHits == 1, "and confirms the entry")
  }

  @Test func switchesWork() async throws {
    let b = Bench()
    _ = try await b.run(Bench.playbook()) { $0.recordMemory = false }
    #expect(b.memory.count == 0)
    _ = try await b.run(Bench.playbook())
    #expect(try await b.run(Bench.playbook()) { $0.useMemory = false }.memoryHits == 0)
  }

  @Test func listingFollowsTheScenario() async throws {
    let b = Bench()
    _ = try await b.run(Bench.playbook())
    #expect(b.memory.all.map(\.step) == Bench.login)
  }

  @Test func twoRunsLearningTheSamePlaybookKeepBoth() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    func key(_ p: Platform, _ step: String) -> MemoryKey { MemoryKey(playbookId: "p", platform: p, scenario: "s", step: step, signature: "x") }
    let tap = [StoredAction(kind: .tap, locator: nil, relativePoint: nil, screen: nil, text: nil)]
    let a = DecisionMemory(root: root, playbookId: "p"), b = DecisionMemory(root: root, playbookId: "p")
    try a.record(key(.ios, "one"), actions: tap, lane: .heuristic)
    try b.record(key(.android, "one"), actions: tap, lane: .heuristic)
    try a.record(key(.ios, "two"), actions: tap, lane: .heuristic)
    #expect(DecisionMemory(root: root, playbookId: "p").count == 3)
    // What one forgets on purpose doesn't come back from the file.
    try a.invalidate(key(.android, "one"))
    #expect(DecisionMemory(root: root, playbookId: "p").count == 2)
  }

  @Test func damagedFileCountsAsEmpty() throws {
    let b = Bench()
    let u = DecisionMemory.url(root: b.root, playbookId: "x")
    try FileManager.default.createDirectory(at: b.root, withIntermediateDirectories: true)
    try "{ not json".write(to: u, atomically: true, encoding: .utf8)
    #expect(DecisionMemory(root: b.root, playbookId: "x").count == 0)
  }
}

@Suite struct ResolverTests {
  func tree(_ e: [(String, String?, String?)]) -> UITree {
    UITree(platform: .ios, screenSize: Point(x: 400, y: 800), elements: e.enumerated().map {
      UIElement(ref: "e\($0 + 1)", role: $1.0, label: $1.1, identifier: $1.2, frame: Rect(x: 0, y: Double($0) * 50, width: 100, height: 40))
    }, capturedAtMs: 0, captureMs: 0)
  }
  @Test func prefersIdentifierThenHittableThenWords() {
    let t = tree([("text", "Login", nil), ("button", "Login", "b1"), ("button", "Bookmark", nil), ("button", "OK, got it", nil), ("text", "x", "Login-screen")])
    #expect(ElementResolver.resolve(PlannedAction(kind: .tap, label: "Login"), in: t)?.ref == "e2")
    #expect(ElementResolver.resolve(PlannedAction(kind: .tap, label: "ok"), in: t)?.ref == "e4")
    #expect(ElementResolver.resolve(PlannedAction(kind: .tap, label: "Boo"), in: t) == nil)
    #expect(ElementResolver.resolve(PlannedAction(kind: .tap, ref: "@e3"), in: t)?.ref == "e3")
    #expect(ElementResolver.resolve(PlannedAction(kind: .tap, identifier: "nope", label: "Login"), in: t)?.ref == "e2")
  }
  @Test func ambiguousLocatorNeedsItsNeighbours() {
    let rows = [("text", "Milk", nil), ("button", "Add", nil), ("text", "Eggs", nil), ("button", "Add", nil)] as [(String, String?, String?)]
    let l = ElementResolver.locator(for: tree(rows).elements[3], in: tree(rows))
    #expect(ElementResolver.resolve(l, in: tree(rows))?.ref == "e4")
    #expect(ElementResolver.resolve(l, in: tree([rows[2], rows[3], rows[0], rows[1]])) == nil)
    // Equal rows under a title: the title belongs to none of them.
    let equal = tree([("text", "Orders", nil), ("text", "Order", nil), ("button", "Open", nil), ("text", "Order", nil), ("button", "Open", nil)])
    for i in [2, 4] { #expect(!ElementResolver.locator(for: equal.elements[i], in: equal).isReplayable) }
  }
  @Test func gestures() {
    #expect(StepExecutor.waitMs("2s") == 2000); #expect(StepExecutor.waitMs("500") == 500); #expect(StepExecutor.waitMs("500ms") == 500)
    #expect(StepExecutor.waitMs("junk") == 1000); #expect(StepExecutor.waitMs("1e99") == 60_000)
    guard case let .swipe(from, to, _) = StepExecutor.swipe("left", on: Rect(x: 0, y: 0, width: 400, height: 800)) else { return }
    #expect(from.x > to.x && from.y == to.y)
  }
}
