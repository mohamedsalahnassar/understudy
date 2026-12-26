import Foundation
import PlaybookKit
import Testing
import UnderstudyCore
@testable import Engine

/// The simulated app with a dialog on top that nobody asked for. Like on a real device, only the dialog is readable then.
final class PopupDevice: DeviceDriver, @unchecked Sendable {
  struct Dialog { var texts: [String]; var buttons: [String]; var staysOpen = false }
  static let camera = Dialog(texts: ["\u{201C}demo\u{201D} Would Like to Access the Camera", "For automated tests."], buttons: ["Don\u{2019}t Allow", "Allow"])
  static let notifications = Dialog(texts: ["\u{201C}demo\u{201D} Would Like to Send You Notifications"], buttons: ["Don\u{2019}t Allow", "Allow"])
  static let offer = Dialog(texts: ["Summer sale", "Everything is cheaper today."], buttons: ["Shop now", "Not now"])
  static let payment = Dialog(texts: ["Payment failed", "Your card was declined."], buttons: ["OK"])

  let app = SimulatedDevice()
  private let lock = NSLock()
  private var dialogs: [Dialog], after: Int, onTap: Bool, showing = false, _tapped: [String] = [], launched: Bool
  /// The dialogs come up one after the other once `after` snapshots were taken since the launch, or (`onTap`) swallow the first tap after that.
  /// `leftover`: the first one is open before the launch.
  init(_ dialogs: [Dialog], after: Int = 0, onTap: Bool = false, leftover: Bool = false) {
    self.dialogs = dialogs; self.after = after; self.onTap = onTap; launched = leftover
  }
  var tapped: [String] { lock.withLock { _tapped } }
  var info: DeviceInfo { app.info }
  func launch(appId: String, resetState: Bool, arguments: [String]) async throws { lock.withLock { launched = true }; try await app.launch(appId: appId, resetState: resetState, arguments: arguments) }
  func terminate(appId: String) async throws {}
  func screenshot() async throws -> Screenshot { try await app.screenshot() }
  func waitForSettle(quietMs: Int, timeoutMs: Int) async throws -> Double { 1 }

  private static func tree(_ d: Dialog) -> UITree {
    var e: [UIElement] = []
    for t in d.texts { e.append(UIElement(ref: "e\(e.count + 1)", role: "text", label: t, frame: Rect(x: 71, y: 340 + Double(e.count) * 30, width: 260, height: 24))) }
    for b in d.buttons { e.append(UIElement(ref: "e\(e.count + 1)", role: "button", label: b, frame: Rect(x: 57, y: 340 + Double(e.count) * 40, width: 288, height: 48))) }
    return UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: e, capturedAtMs: 0, captureMs: 0)
  }
  func snapshot() async throws -> UITree {
    let dialog: Dialog? = lock.withLock { guard launched else { return nil }; after -= 1; showing = after < 0 && !onTap; return showing ? dialogs.first : nil }
    if let dialog { return Self.tree(dialog) }
    return try await app.snapshot()
  }
  func perform(_ action: DeviceAction, in tree: UITree?) async throws -> ActionOutcome {
    let mine: ActionOutcome? = lock.withLock {
      if onTap, after <= 0, case .tapElement = action { onTap = false; showing = true; return ActionOutcome(ok: false, channel: "test", injectMs: 0, error: "stale element") }
      guard showing, let d = dialogs.first else { return nil }
      guard case let .tapElement(ref) = action, let label = Self.tree(d).element(ref)?.label else { return ActionOutcome(ok: false, channel: "test", injectMs: 0, error: "covered") }
      _tapped.append(label)
      if !d.staysOpen, d.buttons.contains(label) { dialogs.removeFirst() }
      return ActionOutcome(ok: true, channel: "test", injectMs: 0)
    }
    if let mine { return mine }
    return try await app.perform(action, in: tree)
  }
}

@Suite struct InterruptionTests {
  private func run(_ device: PopupDevice, policy: String? = nil, when: [String] = Bench.login, then: [String] = ["I should see \"Success\""],
                   lanes: Lanes = Lanes(heuristic: PhraseDecider())) async throws -> RunResult {
    let b = Bench()
    let p = Bench.playbook(when: when, then: then, extra: policy.map { [InterruptionPolicy.key: $0] } ?? [:])
    let r = RunRequest(playbookPath: p.path, policy: .offline, outputRoot: b.root.path, memoryRoot: b.root.path)
    return try await Runner(device: device, lanes: lanes, memory: nil, sink: nil, timing: Bench.shortWindows).run(p, request: r)
  }

  @Test(arguments: [("dismiss", "Don\u{2019}t Allow"), ("accept", "Allow"), (#"{"access the camera":"accept"}"#, "Allow"), (#"{"access the camera":"accept","default":"dismiss"}"#, "Allow")])
  func aPermissionPromptIsAnsweredAsThePlaybookSaysAndTheStepIsRetried(_ policy: String, _ button: String) async throws {
    let d = PopupDevice([PopupDevice.camera], after: 2)
    let r = try await run(d, policy: policy)
    #expect(r.status == .passed)
    #expect(d.tapped == [button])
    let hit = r.scenarios[0].steps.filter { $0.interruptions != nil }
    #expect(hit.count == 1)
    #expect((hit[0].status, hit[0].deviation) == (.passed, .unexpectedScreen))
    #expect(hit[0].interruptions?.first?.button == button)
    #expect(hit[0].message?.contains("closed the pop-up") == true)
  }

  @Test(arguments: [nil, "fail", #"{"notifications":"dismiss"}"#] as [String?]) func anUnknownPromptFailsTheStepByDefault(_ policy: String?) async throws {
    let d = PopupDevice([PopupDevice.camera])
    let r = try await run(d, policy: policy)
    #expect((r.status, r.scenarios[0].steps[0].deviation) == (.failed, .unexpectedScreen))
    #expect(r.scenarios[0].steps[0].message?.contains("Access the Camera") == true)
    #expect(d.tapped.isEmpty)
  }

  @Test func aKnownHarmlessPromptIsRefusedUnlessThePlaybookForbidsIt() async throws {
    let d = PopupDevice([PopupDevice.notifications], after: 1)
    #expect(try await run(d).status == .passed)
    #expect(d.tapped == ["Don\u{2019}t Allow"])
    let strict = PopupDevice([PopupDevice.notifications], after: 1)
    #expect(try await run(strict, policy: "fail").status == .failed)
    #expect(strict.tapped.isEmpty)
  }

  @Test func anAppPopupInTheWayIsNamedOrHandled() async throws {
    let r = try await run(PopupDevice([PopupDevice.offer], after: 2))
    let failed = r.scenarios[0].steps.first { $0.status == .failed }
    #expect(failed?.deviation == .unexpectedScreen, "\(r.scenarios[0].steps.map { "\($0.status) \($0.deviation) \($0.message ?? "")" })")
    #expect(failed?.message?.contains("Summer sale") == true)
    let d = PopupDevice([PopupDevice.offer], after: 2)
    #expect(try await run(d, policy: "dismiss").status == .passed)
    #expect(d.tapped == ["Not now"])
  }

  @Test func aPopupThatComesUpDuringTheTap() async throws {
    let d = PopupDevice([PopupDevice.camera], after: 2, onTap: true)
    let r = try await run(d, policy: "dismiss")
    #expect(r.status == .passed)
    #expect(d.tapped == ["Don\u{2019}t Allow"])
    let unhandled = try await run(PopupDevice([PopupDevice.offer], after: 2, onTap: true))
    let failed = unhandled.scenarios[0].steps.first { $0.status == .failed }
    #expect(failed?.deviation == .unexpectedScreen)
    #expect(failed?.message?.contains("Summer sale") == true)
  }

  // MARK: Never a pass that isn't one

  /// The app's own message is evidence. "dismiss" for everything must not remove it and let the check pass on what is behind it.
  @Test func dismissingEverythingDoesNotSaveAFailingCheck() async throws {
    let d = PopupDevice([PopupDevice.payment], after: 1)
    let r = try await run(d, policy: "dismiss", when: ["the app is launched", "I tap \"Login\""], then: ["I should see \"input-email\""])
    let last = r.scenarios[0].steps[2]
    #expect((last.status, last.deviation) == (.failed, .assertionFailed))
    #expect(last.message?.contains("Payment failed") == true)
    #expect(d.tapped.isEmpty)
  }

  @Test func aCheckThatIsWrongStaysWrongAfterAPromptWasClosed() async throws {
    let d = PopupDevice([PopupDevice.camera], after: 1)
    let r = try await run(d, policy: "dismiss", when: ["the app is launched"], then: ["I should see \"Welcome back\""])
    let last = r.scenarios[0].steps[1]
    #expect((last.status, last.deviation) == (.failed, .assertionFailed))
    #expect(last.interruptions?.count == 1)
  }

  /// The prompt's own words, and the fact that it hides everything else, prove nothing about the app.
  @Test(arguments: ["I should see \"Camera\"", "I should not see \"input-email\""]) func aSystemPromptSatisfiesNoCheckAboutTheApp(_ check: String) async throws {
    for policy in [nil, "dismiss"] as [String?] {
      let r = try await run(PopupDevice([PopupDevice.camera], after: 1), policy: policy, when: ["the app is launched", "I tap \"Login\""], then: [check])
      let last = r.scenarios[0].steps[2]
      #expect((last.status, last.deviation) == (.failed, policy == nil ? .unexpectedScreen : .assertionFailed), "\(policy ?? "default"): \(last.message ?? "")")
    }
  }

  static let networkError = PopupDevice.Dialog(texts: ["Network error", "The order was not sent."], buttons: ["OK"])
  private func check(_ dialog: PopupDevice.Dialog, _ policy: String, _ then: String, keyword: StepKeyword = .then,
                     lanes: Lanes = Lanes(heuristic: PhraseDecider())) async throws -> (StepResult, [String]) {
    let d = PopupDevice([dialog], after: 1)
    var p = Bench.playbook(when: ["the app is launched", "I tap \"Login\""], then: [then], extra: [InterruptionPolicy.key: policy])
    p.scenarios[0].steps[2].effectiveKeyword = keyword
    let b = Bench()
    let r = try await Runner(device: d, lanes: lanes, memory: nil, sink: nil, timing: Bench.shortWindows)
      .run(p, request: RunRequest(playbookPath: p.path, policy: .offline, outputRoot: b.root.path, memoryRoot: b.root.path))
    return (r.scenarios[0].steps[2], d.tapped)
  }

  /// Closing the message and then finding no message is a false pass, whether the rule names it or not.
  @Test(arguments: [StepKeyword.then, .when]) func aNamedMessageOfTheAppIsNotClosedToMakeANegativeCheckPass(_ keyword: StepKeyword) async throws {
    for policy in [#"{"Network error":"dismiss"}"#, "dismiss"] {
      let (s, tapped) = try await check(Self.networkError, policy, "I should not see \"error\"", keyword: keyword)
      #expect((s.status, s.deviation) == (.failed, .assertionFailed), "\(policy) \(keyword)")
      #expect(s.message?.contains("The order was not sent.") == true)
      #expect(tapped.isEmpty)
    }
  }

  /// Nobody can tell from the words whether the message contradicts a free-form claim, so the judge sees it too.
  @Test func aFreeFormCheckIsJudgedWithTheMessageOnScreen() async throws {
    let judge = StubJudge(passes: false)
    let (s, tapped) = try await check(Self.networkError, #"{"Network error":"dismiss"}"#, "nothing went wrong and the order is complete", lanes: Lanes(heuristic: PhraseDecider(), judge: judge))
    #expect((s.status, s.deviation) == (.failed, .assertionFailed), "\(s.message ?? "")")
    #expect(judge.seen.first?.1.elements.contains { $0.label == "Network error" } == true)
    #expect(tapped.isEmpty)
  }

  @Test func aNamedPopupIsClosedToReachWhatAPositiveCheckIsAbout() async throws {
    let (s, tapped) = try await check(PopupDevice.offer, #"{"Summer sale":"dismiss"}"#, "I should see \"input-email\"")
    #expect((s.status, s.deviation) == (.passed, .unexpectedScreen), "\(s.message ?? "")")
    #expect(tapped == ["Not now"])
    let (wrong, _) = try await check(PopupDevice.offer, #"{"Summer sale":"dismiss"}"#, "I should see \"Welcome back\"")
    #expect((wrong.status, wrong.deviation) == (.failed, .assertionFailed))
  }

  /// The pop-up doesn't say it, so what counts is the screen behind it.
  @Test func aNegativeCheckLooksBehindAPopupThatHasNothingToDoWithIt() async throws {
    let (s, _) = try await check(PopupDevice.offer, #"{"Summer sale":"dismiss"}"#, "I should not see \"input-email\"")
    #expect((s.status, s.deviation) == (.failed, .assertionFailed))
    let (fine, tapped) = try await check(PopupDevice.offer, #"{"Summer sale":"dismiss"}"#, "I should not see \"error\"")
    #expect((fine.status, tapped) == (.passed, ["Not now"]))
  }

  // MARK: Steps about the pop-up itself

  @Test func aStepThatIsAboutThePopupIsNoInterruption() async throws {
    let d = PopupDevice([PopupDevice.camera], after: 1)
    let r = try await run(d, policy: "dismiss", when: ["the app is launched", "I tap \"Allow\""], then: ["I should see \"WEBDRIVER\""])
    #expect(r.status == .passed)
    #expect(d.tapped == ["Allow"])
    #expect(r.scenarios[0].steps.allSatisfy { $0.interruptions == nil })
    let text = try await run(PopupDevice([PopupDevice.camera], after: 1), policy: "dismiss", when: ["the app is launched"], then: ["I should see \"Access the Camera\""])
    #expect(text.status == .passed)
  }

  @Test func aPromptThatDoesNotGoAwayEndsTheStep() async throws {
    var stuck = PopupDevice.camera; stuck.staysOpen = true
    let d = PopupDevice([stuck])
    let r = try await run(d, policy: "dismiss")
    #expect((r.status, r.scenarios[0].steps[0].deviation) == (.failed, .unexpectedScreen))
    #expect(d.tapped.count == 3)
  }

  @Test func aBadPolicyStopsTheRunAndFailsValidation() async throws {
    await #expect(throws: UnderstudyError.self) { try await run(PopupDevice([]), policy: "ignore") }
    #expect(PlaybookValidator.validate(Bench.playbook(extra: [InterruptionPolicy.key: #"{"Sale":"tap"}"#])).contains { $0.contains("dismiss, accept, fail") })
    #expect(!PlaybookValidator.validate(Bench.playbook(extra: [InterruptionPolicy.key: #"{"Sale":"dismiss"}"#])).contains { $0.contains(InterruptionPolicy.key) })
  }

  // MARK: Recognising

  @Test func ordinaryScreensAreNoPopups() async throws {
    let d = SimulatedDevice()
    try await d.launch(appId: "x", resetState: false, arguments: [])
    #expect(Popup(try await d.snapshot()) == nil)
    func page(_ e: [UIElement]) -> Popup? { Popup(UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: e, capturedAtMs: 0, captureMs: 0)) }
    // an onboarding page: a title at the top, a button at the bottom
    #expect(page([UIElement(ref: "e1", role: "text", label: "Welcome", frame: Rect(x: 40, y: 120, width: 300, height: 40)),
                  UIElement(ref: "e2", role: "button", label: "Continue", frame: Rect(x: 38, y: 784, width: 326, height: 52))]) == nil)
  }

  @Test func theOpenInPromptOfADeepLinkIsASystemPromptThatAcceptCanAnswer() {
    let tree = UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: [
      UIElement(ref: "t", role: "text", label: "Open in \u{201C}demo\u{201D}?", frame: Rect(x: 71, y: 390, width: 260, height: 24)),
      UIElement(ref: "c", role: "button", label: "Cancel", frame: Rect(x: 57, y: 430, width: 288, height: 48)),
      UIElement(ref: "o", role: "button", label: "Open", frame: Rect(x: 57, y: 480, width: 288, height: 48))], capturedAtMs: 0, captureMs: 0)
    let popup = Popup(tree)!
    #expect(popup.isSystem)
    guard case let .tap(b, _, _) = popup.decision(.init(named: ["Open in": .accept]), isCheck: true) else { Issue.record("not answered"); return }
    #expect(b.label == "Open")
    if case .fail = popup.decision(.init(), isCheck: false) {} else { Issue.record("an unnamed deep-link prompt must not be answered") }
  }

  @Test func theBlanketPolicyOnlyPressesButtonsItKnows() {
    func popup(_ buttons: [String]) -> Popup {
      Popup(UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: [UIElement(ref: "t", role: "text", label: "Hello", frame: Rect(x: 71, y: 390, width: 260, height: 24))]
        + buttons.enumerated().map { UIElement(ref: "b\($0)", role: "button", label: $1, frame: Rect(x: 57, y: 430 + Double($0) * 50, width: 288, height: 48)) }, capturedAtMs: 0, captureMs: 0))!
    }
    func pressed(_ buttons: [String], _ policy: InterruptionPolicy) -> String? {
      if case let .tap(b, _, _) = popup(buttons).decision(policy, isCheck: false) { return b.label }
      return nil
    }
    #expect(pressed(["Delete everything"], .init(fallback: .dismiss)) == nil)
    #expect(pressed(["Delete everything", "Keep"], .init(named: ["Hello": .dismiss])) == nil)
    #expect(pressed(["Start"], .init(named: ["Hello": .dismiss])) == "Start")
    #expect(pressed(["OK"], .init(fallback: .dismiss)) == "OK")
    #expect(pressed(["OK", "Cancel"], .init(fallback: .dismiss)) == "Cancel")
    #expect(pressed(["OK", "Cancel"], .init(named: ["hel": .dismiss, "hello": .accept])) == "OK")
  }
}

/// The vision model always points somewhere. What it points at has to fit the step, or the model has to say that the target is there.
@Suite struct VisionDoubtTests {
  struct Pointing: VisionGrounder {
    let name = "pointing"
    let point: Point
    let shown: Bool?
    init(point: Point, shown: Bool?) { self.point = point; self.shown = shown }
    func ground(instruction: String, screenshot: Screenshot, screenSize: Point) async throws -> (Point?, ModelUsage) {
      (point, ModelUsage(provider: name, lane: .vision, latencyMs: 1))
    }
    func confirms(_ usage: ModelUsage, instruction: String, screenshot: Screenshot) async throws -> (Bool, ModelUsage)? {
      shown.map { ($0, ModelUsage(provider: name, lane: .vision, latencyMs: 1)) }
    }
  }
  static let loginTab = Point(x: 250, y: 820)

  @Test(arguments: [(false, "open the login page", true, 1), (false, "open the shopping cart", false, 2), (true, "open the place where I sign in", true, 1),
                    (true, "open the shopping cart", true, 2), (nil, "open the shopping cart", true, 1), (true, "go to the place where I sign in", true, 1)] as [(Bool?, String, Bool, Int)])
  func anUnlikelyTargetNeedsAYes(_ shown: Bool?, _ step: String, _ taps: Bool, _ calls: Int) async throws {
    let b = Bench()
    b.lanes.vision = Pointing(point: Self.loginTab, shown: shown)
    let s = try await b.run(Bench.playbook(when: [step], then: ["I should see \"input-email\""])).scenarios[0].steps[0]
    #expect(s.status == (taps ? .passed : .failed))
    #expect(s.deviation == (taps ? .none : .elementNotFound))
    #expect(b.device.performed.isEmpty == !taps)
    #expect(s.models.count == calls)
  }
}
