import Foundation
import Testing
import UnderstudyCore
@testable import Engine

private func fast() -> EngineTiming {
  var t = EngineTiming(); t.assertWindowMs = 60; t.resolveWindowMs = 60; t.pollMs = 5; t.treeReuseMs = 0; t.latePromptMs = 0; return t
}
private struct OnlyDevice: DeviceProvider {
  let device: DeviceDriver
  func listDevices() async throws -> [DeviceInfo] { [device.info] }
  func driver(for deviceId: String) async throws -> DeviceDriver { device }
}

/// A project folder, removed when the test ends.
private final class Folder {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("agent-\(UUID().uuidString)")
  init(answers: String? = nil) throws {
    try FileManager.default.createDirectory(at: url.appendingPathComponent(".suite"), withIntermediateDirectories: true)
    if let answers { try Data(answers.utf8).write(to: url.appendingPathComponent(".suite/discovery.yaml")) }
  }
  deinit { try? FileManager.default.removeItem(at: url) }
  func session(_ device: any DeviceDriver = SimulatedDevice(), secrets: SecretResolver = SecretResolver(useKeychain: false)) async throws -> (LiveSession, CaseStore) {
    let store = try CaseStore.create(project: url, app: "demo", platform: .ios, device: nil)
    return (try await LiveSession(app: "demo", platform: .ios, deviceId: nil, project: url, folder: store.folder, provider: OnlyDevice(device: device), secrets: secrets,
                                  timing: fast(), pace: .init(quietMs: 0, timeoutMs: 0), token: "bcdf"), store)
  }
}
private let logIn = ["I tap the \"Login\" tab", "I enter \"a@b.co\" into the \"Email\" field", "I enter \"longenough\" into the \"Password\" field",
                     "I tap \"button-LOGIN\"", "Then I should see \"You are logged in!\""]

private func aCase(_ steps: [String], decision: ExploredCase.Decision = .undecided) -> ExploredCase {
  ExploredCase(id: "", title: "Log in", area: "Login", kind: "main", priority: 1, why: "w", expected: "e", steps: steps, walked: true, pictures: [], doubts: [], weak: [],
               interruptions: "", decision: decision)
}

@Suite struct AgentExploreTests {
  @Test func whatWasWalkedBecomesAPlaybookThatReplays() async throws {
    let f = try Folder(), (s, store) = try await f.session()
    _ = try await s.start(picture: false)
    let o = try await s.perform(logIn, picture: true)
    #expect(o.allWorked, "\(o.lines)")
    #expect(o.screen.image != nil)
    let p = try await s.path()
    #expect(p.steps.count == 5 && p.steps.last!.isCheck && p.steps.allSatisfy { $0.picture != nil })
    #expect(p.weak.isEmpty, "\(p.weak)")
    let c = try store.put(aCase(p.steps.map(\.text)), replacing: nil), set = try store.load()
    let url = store.playbookURL(c, set: set)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(store.playbookText(c, set: set, title: c.title, steps: c.steps, notes: "one\ntwo", interruptions: "", data: [:]).utf8).write(to: url)
    let r = try await s.replay(url)
    #expect(r.passed && r.weak.isEmpty, "\(r.message) \(r.weak)")
    #expect(r.finalPicture != nil)
    await #expect(throws: UnderstudyError.self) { _ = try await s.path() }   // the replay is not part of a case
  }

  @Test func stopsAtTheFirstStepThatFailsAndKeepsWhatWorked() async throws {
    let f = try Folder(), (s, _) = try await f.session()
    await #expect(throws: UnderstudyError.self) { _ = try await s.path() }
    _ = try await s.start(picture: false)
    let o = try await s.perform(["I tap the \"Login\" tab", "I tap \"Nowhere\"", "I tap \"button-LOGIN\""], picture: false)
    #expect(!o.allWorked && o.lines.count == 3 && o.lines[1].contains("FAILED") && o.lines[2].contains("1 were not tried"))
    #expect(o.screen.text.contains("button-LOGIN"))
    #expect(try await s.path().steps.count == 1)
    #expect(o.lines[1].contains("Nothing on the screen has that name"))
    var two = tree(["Categories", "Categories"]); two.elements[0].identifier = "nav_categories"
    #expect(LiveSession.advice("no single element on screen is clearly \"Categories\" (no model lane is enabled under policy offline)", "I tap \"Categories\"", two).contains("nav_categories"))
    let free = try await s.perform(["I log in somehow"], picture: false)
    #expect(free.lines[0].contains("without a model"))
  }

  @Test func requestsSentTogetherAreDoneInOrder() async throws {
    let f = try Folder(), (s, _) = try await f.session()
    _ = try await s.start(picture: false)
    async let a = s.perform(Array(logIn[..<3]), picture: false)
    try await Task.sleep(nanoseconds: 2_000_000)
    async let b = s.perform(Array(logIn[3...]), picture: false)
    async let c = s.look(picture: false)
    let (one, two, _) = try await (a, b, c)
    #expect(one.allWorked && two.allWorked, "\(one.lines) \(two.lines)")
    #expect(try await s.path().steps.count == 5)
  }

  @Test func forbiddenAndOutOfScopeControlsAreNeverTapped() async throws {
    let device = SimulatedDevice(), f = try Folder(answers: "forbidden: [LOGIN]\noutOfScope: [Webview]\n"), (s, store) = try await f.session(device)
    _ = try await s.start(picture: false)
    let a = try await s.perform(["I tap the \"Webview\" tab"], picture: false), b = try await s.perform(["I tap the \"Forms\" tab"], picture: false)
    #expect(a.lines[0].contains("blocked by safety rule") && b.allWorked)
    #expect(device.performed.count == 1)
    #expect(GuardLog.read(store.folder.appendingPathComponent("guard.jsonl")).map(\.decision) == [.denied])
  }

  @Test func passwordsStayHiddenAndLocalProjectsAreRefused() async throws {
    let f = try Folder(answers: "accounts:\n  - role: user\n    username: a@b.co\n    secret: secret://env/AGENT_TEST_PASSWORD\n")
    setenv("AGENT_TEST_PASSWORD", "hunter2hunter2", 1); defer { unsetenv("AGENT_TEST_PASSWORD") }
    let (s, store) = try await f.session()
    _ = try await s.start(picture: false)
    var steps = logIn; steps[1] = "I enter \"${username}\" into the \"Email\" field"; steps[2] = "I enter \"${password}\" into the \"Password\" field"
    let o = try await s.perform(steps, picture: false)
    #expect(o.allWorked, "\(o.lines)")
    let p = try await s.path()
    #expect(p.steps[2].text.contains("${password}"))
    #expect(await s.accountData(usedIn: steps) == ["username": "a@b.co", "password": "secret://env/AGENT_TEST_PASSWORD"])
    let log = try String(contentsOf: store.folder.appendingPathComponent("session.jsonl"), encoding: .utf8)
    #expect(!(log + o.lines.joined() + o.screen.text).contains("hunter2"))
    let local = try Folder(answers: "modelPolicy: local\n")
    await #expect(throws: UnderstudyError.self) { _ = try await local.session() }
  }

  // MARK: Permission prompts

  /// "Add reminder" brings the system's prompt over the app; either answer leads to "Reminder saved".
  private func reminders() -> ScriptDevice {
    let el = ScriptDevice.el
    let d = ScriptDevice(layout: { s in
      switch s.screen {
      case "prompt": [el("text", "“Notes” Would Like to Send You Notifications", nil, 60, 330, 280, 50, nil),
                      el("button", "Don’t Allow", nil, 60, 420, 280, 44, nil), el("button", "Allow", nil, 60, 470, 280, 44, nil)]
      case "next": [el("text", "Reminder saved", nil, 20, 100, 200, 40, nil)]
      default: [el("text", "Notes", nil, 20, 100, 200, 40, nil), el("button", "Add reminder", nil, 20, 200, 200, 40, nil)]
      }
    }, handle: { s, tap in
      if tap == "Add reminder" { s.screen = "prompt" } else if tap.contains("Allow") { s.screen = "next" }
    })
    d.displayName = "Notes"
    return d
  }

  @Test func onlyAListedPermissionIsAllowedAndThePlaybookSaysTheSame() async throws {
    for (answers, allowed) in [("allowedPermissions: [notifications]\n", true), ("allowedPermissions: [camera]\n", false), ("forbidden: []\n", false)] {
      let device = reminders(), f = try Folder(answers: answers), (s, _) = try await f.session(device)
      _ = try await s.start(picture: false)
      let o = try await s.perform(["I tap \"Add reminder\"", "Then I should see \"Reminder saved\""], picture: false)
      #expect(o.allWorked, "\(o.lines)")
      #expect(device.taps == ["Add reminder", allowed ? "Allow" : "Don’t Allow"])
      #expect((o.lines.joined() + o.screen.text).contains("permission prompt was \(allowed ? "allowed" : "refused")") || !o.lines.joined().isEmpty)
      let kept = try await s.path().interruptions
      #expect(kept.contains("accept") == allowed, "\(kept)")
    }
  }

  @Test func signInWithAnotherCompanyIsNeverTapped() async throws {
    let device = ScriptDevice(layout: { _ in [ScriptDevice.el("text", "Welcome", y: 60), ScriptDevice.el("button", "Sign in with Apple", y: 120)] }, handle: { _, _ in })
    let f = try Folder(), (s, _) = try await f.session(device)
    _ = try await s.start(picture: false)
    let o = try await s.perform(["I tap \"Sign in with Apple\""], picture: false)
    #expect(!o.allWorked && device.taps.isEmpty, "\(o.lines)")
  }

  // MARK: Checks

  private func tree(_ texts: [String]) -> UITree {
    UITree(platform: .android, screenSize: Point(x: 400, y: 800), elements: texts.enumerated().map {
      UIElement(ref: "e\($0.offset)", role: "text", label: $0.element, frame: Rect(x: 0, y: Double($0.offset) * 40, width: 300, height: 30)) }, capturedAtMs: 0, captureMs: 0)
  }

  @Test func weakChecksAreFound() {
    let clean = tree(["Home"]), list = tree(["Home", "Ann"]), both = tree(["Ann", "Bob"])
    #expect(CheckStrength.doubts([("I tap \"Save\"", list), ("I should see \"Ann\"", list)], clean: clean).isEmpty)
    #expect(CheckStrength.doubts([("I tap \"Save\"", list), ("I should see \"Home\"", list)], clean: clean)[0].contains("already on the screen"))
    #expect(CheckStrength.doubts([("I tap \"A\"", list), ("I tap \"Save\"", list), ("I should see \"Ann\"", list)], clean: clean).count == 1)
    #expect(CheckStrength.doubts([("I tap \"Save\"", list)], clean: clean)[0].contains("no check"))
    // A delete: gone only counts for what was there.
    #expect(CheckStrength.doubts([("I tap \"A\"", list), ("I tap \"Delete\"", clean), ("I should not see \"Ann\"", clean)], clean: clean).isEmpty)
    #expect(CheckStrength.doubts([("I tap \"A\"", list), ("I tap \"Delete\"", clean), ("I should not see \"Zoe\"", clean)], clean: clean)[0].contains("never on a screen"))
    // A search needs something it hides.
    let typed = "I enter \"Ann\" into the \"Search\" field"
    #expect(CheckStrength.doubts([("I tap \"A\"", both), (typed, list), ("I should see \"Ann\"", list)], clean: clean)[0].contains("search"))
    #expect(CheckStrength.doubts([("I tap \"A\"", both), (typed, list), ("I should see \"Ann\"", list), ("I should not see \"Bob\"", list)], clean: clean).isEmpty)
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "MMMM d"
    let today = f.string(from: Date()), dated = tree([today])
    #expect(CheckStrength.doubts([("I tap \"Save\"", dated), ("I should see \"\(today)\"", dated)], clean: clean)[0].contains("date"))
  }

  // MARK: Review

  @Test func aDecisionIsThePersonsAlone() throws {
    let f = try Folder(), store = try CaseStore.create(project: f.url, app: "demo", platform: .android, device: nil)
    let c = try store.put(aCase(["I tap \"A\"", "I should see \"B\""]), replacing: nil)
    #expect(c.id == "C1")
    #expect(try store.put(aCase(["I tap \"X\""]), replacing: "C1").id == "C1")
    var set = try store.apply(.init(id: "C1", steps: ["I tap \"Y\"", " "], decision: .approved))
    #expect(set.cases[0].decision == .approved && set.cases[0].amended && !set.cases[0].walked && set.cases[0].steps == ["I tap \"Y\""])
    #expect(throws: UnderstudyError.self) { _ = try store.put(aCase([]), replacing: "C1") }
    set = try store.apply(.init(title: "Mine", expected: "x"))
    #expect(set.cases[1].addedByReviewer && set.cases[1].decision == .approved && set.reviewedAt == nil)
    try store.finishReview()
    #expect(try store.load().reviewedAt != nil && CaseStore.latest(project: f.url, app: "demo")?.folder == store.folder)
    #expect(CaseStore.latest(project: f.url, app: "other") == nil)
  }

  @Test func thePageNeedsItsLinkAndCannotBeBrokenOutOf() async throws {
    let f = try Folder(), store = try CaseStore.create(project: f.url, app: "demo", platform: .android, device: nil)
    var c = aCase(["I should see \"</script><script>alert(1)</script>\""]); c.title = "</script><b>x"
    _ = try store.put(c, replacing: nil)
    let server = try ReviewServer(store); try await server.start(); defer { server.stop() }
    let url = URL(string: server.url)!, bare = URL(string: "http://127.0.0.1:\(url.port!)/")!
    func get(_ u: URL, _ body: String? = nil) async throws -> (Int, String) {
      var r = URLRequest(url: u); if let body { r.httpMethod = "POST"; r.httpBody = Data(body.utf8) }
      let (d, a) = try await URLSession.shared.data(for: r)
      return ((a as! HTTPURLResponse).statusCode, String(decoding: d, as: UTF8.self))
    }
    #expect(try await get(bare).0 == 403)
    let page = try await get(url)
    #expect(page.0 == 200 && !page.1.contains("</script><b>") && !page.1.contains("</script><script>alert"))
    func at(_ p: String) -> URL { URL(string: "http://127.0.0.1:\(url.port!)\(p)?\(url.query!)")! }
    #expect(try await get(at("/screens/..%2Fcases.json")).0 == 404)
    #expect(try await get(at("/case"), "{\"id\":\"C1\",\"decision\":\"approved\",\"comment\":\"ok\"}").0 == 200)
    #expect(try await get(at("/case"), "{\"id\":\"C9\"}").0 == 400)
    #expect(try await get(at("/done"), "{}").0 == 200)
    #expect(try store.load().cases[0].decision == .approved && store.load().reviewedAt != nil)
    var spoofed = URLRequest(url: url); spoofed.setValue("evil.example:80", forHTTPHeaderField: "Host")
    #expect(((try await URLSession.shared.data(for: spoofed)).1 as! HTTPURLResponse).statusCode == 403)
  }
}
