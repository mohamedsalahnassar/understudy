import Foundation
import Testing
import UnderstudyCore
@testable import Engine

/// Safety rails: the guard stops forbidden actions before they reach the device.
@Suite struct ActionGuardTests {
  /// Launches the simulated app on its Login tab and returns the guarded driver, the device and the log folder.
  static func loginScreen(_ rules: [ForbiddenRule], confirm: @escaping @Sendable (String) -> Bool = GuardConfirm.decline)
    async throws -> (guarded: GuardedDriver, device: SimulatedDevice, dir: URL, tree: UITree) {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("guard-tests-\(UUID().uuidString)")
    let device = SimulatedDevice()
    let g = GuardedDriver(device, rules: rules, confirm: confirm)
    g.attachLog(dir.appendingPathComponent("guard.jsonl"))
    try await g.launch(appId: "app", resetState: true, arguments: [])
    var tree = try await g.snapshot()
    let tab = try #require(tree.elements.first { $0.role == "tab" && $0.label == "Login" })
    #expect(try await g.perform(.tapElement(ref: tab.ref), in: tree).ok)
    tree = try await g.snapshot()
    return (g, device, dir, tree)
  }
  static func element(_ tree: UITree, id: String) throws -> UIElement { try #require(tree.elements.first { $0.identifier == id }) }
  static func logged(_ dir: URL) -> [GuardRecord] { GuardLog.read(dir.appendingPathComponent("guard.jsonl")) }
  static func tapCount(_ d: SimulatedDevice) -> Int { d.performed.filter { if case .tapElement = $0 { return true }; if case .tapPoint = $0 { return true }; return false }.count }

  static let denySignUp = [ForbiddenRule(pattern: "Sign up", reason: "test", source: "test")]

  @Test func deniedTapNeverReachesTheDevice() async throws {
    let (g, d, dir, tree) = try await Self.loginScreen(Self.denySignUp)
    let before = d.performed.count
    let signUp = try Self.element(tree, id: "button-sign-up-container")
    do { _ = try await g.perform(.tapElement(ref: signUp.ref), in: tree); Issue.record("the tap went through") }
    catch let f as StepFailure {
      #expect(f.blocked && f.deviation == .unexpectedScreen)
      #expect(f.message.contains("Sign up") && f.message.contains("Nothing was sent to the device"), "\(f.message)")
    }
    #expect(d.performed.count == before)
    let records = Self.logged(dir)
    #expect(records.count == 1)
    #expect(records.first?.decision == .denied && records.first?.rule == "Sign up" && records.first?.targetLabel == "Sign up")
  }

  @Test func tapByPointResolvesTheElementUnderIt() async throws {
    let (g, d, dir, tree) = try await Self.loginScreen(Self.denySignUp)
    let signUp = try Self.element(tree, id: "button-sign-up-container")
    let before = d.performed.count
    await #expect(throws: StepFailure.self) { _ = try await g.perform(.tapPoint(Point(x: signUp.frame.midX, y: signUp.frame.midY)), in: nil) }
    #expect(d.performed.count == before, "the point is resolved from the last snapshot, with no tree passed")
    #expect(Self.logged(dir).first?.decision == .denied)
    // A point over something harmless still goes through.
    let login = try Self.element(tree, id: "button-login-container")
    #expect(try await g.perform(.tapPoint(Point(x: login.frame.midX, y: login.frame.midY)), in: nil).ok)
  }

  @Test func confirmDeclinedInCI() async throws {
    let rules = [ForbiddenRule(pattern: "Sign up", effect: .confirm, reason: "creates a real account", source: "test")]
    let (g, d, dir, tree) = try await Self.loginScreen(rules, confirm: GuardConfirm.decline)
    let before = d.performed.count
    let signUp = try Self.element(tree, id: "button-sign-up-container")
    await #expect(throws: StepFailure.self) { _ = try await g.perform(.tapElement(ref: signUp.ref), in: tree) }
    #expect(d.performed.count == before)
    #expect(Self.logged(dir).map(\.decision) == [.declined])
  }

  @Test func confirmAcceptedGoesThroughAndIsLogged() async throws {
    let rules = [ForbiddenRule(pattern: "Sign up", effect: .confirm, reason: "creates a real account", source: "test")]
    let (g, d, dir, tree) = try await Self.loginScreen(rules, confirm: { _ in true })
    let signUp = try Self.element(tree, id: "button-sign-up-container")
    #expect(try await g.perform(.tapElement(ref: signUp.ref), in: tree).ok)
    #expect(Self.tapCount(d) == 2)
    #expect(Self.logged(dir).map(\.decision) == [.confirmed])
  }

  @Test func allowedActionsAreNotLogged() async throws {
    let (g, d, dir, tree) = try await Self.loginScreen(Self.denySignUp)
    let email = try Self.element(tree, id: "input-email")
    #expect(try await g.perform(.tapElement(ref: email.ref), in: tree).ok)
    #expect(try await g.perform(.typeText(ref: email.ref, text: "a@b.c"), in: tree).ok)
    #expect(Self.tapCount(d) == 2)
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("guard.jsonl").path), "nothing matched, so nothing is written")
  }

  @Test func typingIntoADeniedFieldIsBlocked() async throws {
    let rules = [ForbiddenRule(pattern: "input-password", roles: ["secureTextField"], reason: "never type passwords", source: "test")]
    let (g, d, dir, tree) = try await Self.loginScreen(rules)
    let password = try Self.element(tree, id: "input-password")
    let before = d.performed.count
    await #expect(throws: StepFailure.self) { _ = try await g.perform(.typeText(ref: password.ref, text: "secret"), in: tree) }
    #expect(d.performed.count == before)
    #expect(Self.logged(dir).first?.targetRole == "secureTextField")
    // Typing into the focused field after tapping the denied one is also blocked: the tap itself already was.
    await #expect(throws: StepFailure.self) { _ = try await g.perform(.tapElement(ref: password.ref), in: tree) }
  }

  @Test func swipeStartingOnADeniedElementIsBlocked() async throws {
    let (g, d, _, tree) = try await Self.loginScreen(Self.denySignUp)
    let signUp = try Self.element(tree, id: "button-sign-up-container")
    let before = d.performed.count
    await #expect(throws: StepFailure.self) {
      _ = try await g.perform(.swipe(from: Point(x: signUp.frame.midX, y: signUp.frame.midY), to: Point(x: 10, y: 10), durationMs: 100), in: tree)
    }
    #expect(d.performed.count == before)
  }

  @Test func aReplayedMemoryEntryOnANowDeniedElementIsBlockedNotExecuted() async throws {
    let b = Bench()
    let p = Bench.playbook(when: Bench.login, then: ["I should see \"Success\""])
    let first = try await b.run(p)
    #expect(first.status == .passed, "recorded: \(first.scenarios.flatMap(\.steps).map(\.message))")
    // Same app, same memory, but the questionnaire now forbids the submit button.
    b.device = SimulatedDevice()
    let rules = [ForbiddenRule(pattern: "*-LOGIN", roles: ["button"], reason: "now forbidden", source: "test")]
    let guarded = GuardedDriver(b.device, rules: rules, confirm: GuardConfirm.decline)
    var r = RunRequest(playbookPath: p.path, policy: .offline, outputRoot: b.root.appendingPathComponent("runs").path,
                       memoryRoot: b.root.appendingPathComponent("memory").path)
    r.expectZeroModelCalls = true
    let second = try await Runner(device: guarded, lanes: b.lanes, memory: b.memory, sink: nil, secrets: b.secrets, timing: b.timing).run(p, request: r)
    #expect(second.status == .failed)
    let blocked = try #require(second.scenarios.flatMap(\.steps).first { $0.status == .failed })
    #expect(blocked.deviation == .unexpectedScreen && (blocked.message ?? "").contains("blocked by safety rule"), "\(blocked.message ?? "")")
    let sent = guarded.log.records
    #expect(sent.count == 1 && sent[0].decision == .denied)
    #expect(second.modelCalls == 0, "a blocked replay does not fall back to a model")
    let file = b.dir(second).appendingPathComponent("guard.jsonl")
    #expect(GuardLog.read(file).first?.decision == .denied, "the runner points the log at the run folder")
    // The Success alert never appeared: the submit was never tapped.
    let tree = try await b.device.snapshot()
    #expect(!tree.elements.contains { $0.label == "Success" })
  }
}

@Suite struct RuleMatchingTests {
  let g = RuleGuard(rules: BuiltinGuardRules.rules + [ForbiddenRule(pattern: "pay*saved*card", reason: "x"), ForbiddenRule(pattern: "Remove-Item", reason: "y")])
  func el(_ role: String, _ label: String?, id: String? = nil, value: String? = nil) -> UIElement {
    UIElement(ref: "e1", role: role, label: label, identifier: id, value: value, frame: Rect(x: 0, y: 0, width: 10, height: 10))
  }
  func decision(_ e: UIElement) -> GuardDecision { g.check(.tapElement(ref: "e1"), target: e).decision }

  @Test func builtInsDenyDestructiveAndAskAboutReal() {
    #expect(decision(el("button", "Delete account")) == .denied)
    #expect(decision(el("button", "DELETE ACCOUNT")) == .denied, "case does not matter")
    #expect(decision(el("button", "Reset all settings")) == .denied)
    #expect(decision(el("button", "Sign out of all devices")) == .denied)
    #expect(decision(el("button", "Erase all content and settings")) == .denied)
    #expect(decision(el("button", "Buy now")) == .confirmed)
    #expect(decision(el("button", "Call")) == .confirmed)
    #expect(decision(el("link", "Call support")) == .confirmed)
    #expect(decision(el("button", "Send to Alex")) == .confirmed)
  }
  @Test func ordinaryControlsPass() {
    for e in [el("button", "Log out"), el("button", "Place order"), el("text", "Recall notice"), el("button", "Callback"), el("text", "Call", id: nil), el("button", "Send")] {
      #expect(decision(e) == .allowed, "\(e.label ?? "")")
    }
  }
  @Test func globsAndIdentifiersAndRoles() {
    #expect(decision(el("button", "Pay with saved card")) == .denied)
    #expect(decision(el("button", "x", id: "delete-account-button")) == .denied, "identifier words count")
    #expect(decision(el("button", "x", id: "remove_item")) == .denied)
    #expect(decision(el("textField", "Notes", value: "please delete account")) == .allowed, "typed text is not a name")
    #expect(decision(el("text", "Call us on 555")) == .allowed, "the built-in call rule is for buttons and links")
  }
  @Test func toolCallsUseTheSameRules() {
    #expect(g.checkTool(name: "shop-api.delete account").decision == .denied)
    #expect(g.checkTool(name: "shop-api.cancel_order").decision == .allowed)
    #expect(RuleGuard(rules: [ForbiddenRule(pattern: "destructive", reason: "z")]).checkTool(name: "x.y", annotations: ["destructive"]).decision == .denied)
  }
  @Test func nonUIActionsAndMissingTargetsAreAllowed() {
    #expect(g.check(.scroll(direction: "down"), target: el("button", "Delete account")).decision == .allowed)
    #expect(g.check(.tapPoint(Point(x: 1, y: 1)), target: nil).decision == .allowed)
  }
}

@Suite struct DiscoveryFileTests {
  func tmp() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("disc-\(UUID().uuidString)") }

  @Test func forbiddenAnswersBecomeRulesAndConfirmPrefixAsks() throws {
    var a = DiscoveryAnswers(); a.forbidden = ["Delete account", "confirm: Send", "  "]
    let r = DiscoveryFile.rules(from: a)
    #expect(r.map(\.pattern) == ["Delete account", "Send"] && r.map(\.effect) == [.deny, .confirm] && r.allSatisfy { $0.source == "questionnaire 12" })
  }
  @Test func credentialsAreRefused() throws {
    let bad = "accounts:\n  - role: retail\n    secret: hunter2\n"
    #expect(throws: UnderstudyError.self) { try DiscoveryFile.parse(bad) }
    let ok = try DiscoveryFile.parse("accounts:\n  - role: retail\n    secret: secret://env/RETAIL_PW\n  - role: guest\n")
    #expect(ok.accounts?.count == 2)
    var a = DiscoveryAnswers()
    #expect(throws: UnderstudyError.self) { try DiscoveryFile.set(DiscoveryFile.questions.first { $0.key == "accounts" }!, from: "retail=hunter2", in: &a) }
  }
  @Test func saveCompileAndLoadRoundTrip() throws {
    let root = tmp(); defer { try? FileManager.default.removeItem(at: root) }
    var a = DiscoveryAnswers()
    a.appSummary = "A shop"; a.forbidden = ["Pay with saved card"]; a.deepLinks = ["shopfixture://cart"]; a.expectedPopups = ["Allow notifications"]
    a.dataTools = ["openapi: shop.yaml"]; a.modelPolicy = "local"
    let file = root.appendingPathComponent(DiscoveryFile.relativePath)
    try DiscoveryFile.save(a, to: file)
    #expect(try DiscoveryFile.load(file) == a)
    let c = try DiscoveryFile.compile(a, project: root)
    #expect(c.toolsStubWritten && c.deepLinkShortcuts == ["open shopfixture://cart"] && c.interruptHints.count == 1)
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(".understudy/discovery/compiled.json").path))
    // An existing tools.yaml is never overwritten.
    let tools = root.appendingPathComponent(".suite/tools.yaml")
    try "policy:\n  deny_actions: [\"Pay now\"]\n".write(to: tools, atomically: true, encoding: .utf8)
    #expect(try DiscoveryFile.compile(a, project: root).toolsStubWritten == false)
    let rules = try GuardRules.load(playbook: root.appendingPathComponent("x.feature.md"))
    #expect(rules.contains { $0.pattern == "Pay with saved card" && $0.source == "questionnaire 12" })
    #expect(rules.contains { $0.pattern == "Pay now" && ($0.source ?? "").hasPrefix("policy") })
    #expect(rules.contains { $0.source == "builtin" })
  }
  @Test func everyQuestionIsAskedAndNumberedOneToSeventeen() {
    #expect(Set(DiscoveryFile.questions.map(\.number)) == Set(1...17))
  }
}
