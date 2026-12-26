// What may be tapped while an app is explored, and what of a screen may leave the Mac.
import Foundation
import PlaybookKit
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct TouchRulesTests {
  @Test func updateNextToAFormSavesTheForm() {
    let button = ScriptDevice.el("button", "Update", y: 200)
    func tree(_ e: [UIElement]) -> UITree { UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: e, capturedAtMs: 0, captureMs: 0) }
    #expect(TouchRules.leadsOutside(button, in: tree([ScriptDevice.el("textField", "Name", "name", y: 100), button])) == nil)
    #expect(TouchRules.leadsOutside(button, in: tree([button])) != nil)
  }

  @Test func theGuardedDriverRefusesLiveSignInOnlyWhileDiscovering() async throws {
    let device = ScriptDevice(layout: { _ in [ScriptDevice.el("button", "Sign in with Apple", y: 120)] }, handle: { _, _ in })
    let exploring = GuardedDriver(device, rules: [], discovering: true), tree = try await exploring.snapshot()
    await #expect(throws: StepFailure.self) { _ = try await exploring.perform(.tapElement(ref: "e1"), in: tree) }
    #expect(device.taps.isEmpty)
    // A person wrote this step, so it is done.
    _ = try await GuardedDriver(device, rules: []).perform(.tapElement(ref: "e1"), in: tree)
    #expect(device.taps == ["Sign in with Apple"])
  }

  @Test func aSwipeOnANamedRowIsHeldToTheRulesForDeleting() async throws {
    let device = ScriptDevice(layout: { _ in [ScriptDevice.el("cell", "Milk", y: 120)] }, handle: { _, _ in })
    func guarded(_ patterns: [String]) -> GuardedDriver {
      GuardedDriver(device, rules: patterns.map { ForbiddenRule(pattern: $0, reason: "test", source: "test") }, discovering: true, scrolling: true)
    }
    let free = guarded(["delete all*"]), tree = try await free.snapshot()
    #expect(try await free.perform(.swipeRow(ref: "e1", direction: "left"), in: tree).ok)
    #expect(try await free.perform(.longPress(ref: "e1"), in: tree).ok)
    for p in ["delete", "remove", "Milk"] {
      await #expect(throws: StepFailure.self, "\(p)") { _ = try await guarded([p]).perform(.swipeRow(ref: "e1", direction: "left"), in: tree) }
    }
    await #expect(throws: StepFailure.self) { _ = try await guarded(["Milk"]).perform(.longPress(ref: "e1"), in: tree) }
    #expect(try await guarded(["delete"]).perform(.longPress(ref: "e1"), in: tree).ok)      // shows a menu; what it holds is judged when tapped
    // Without a name the row is there by accident.
    let e = tree.elements[0].frame
    await #expect(throws: StepFailure.self) { _ = try await free.perform(.swipe(from: Point(x: e.midX, y: e.midY), to: Point(x: e.midX - 150, y: e.midY), durationMs: 250), in: tree) }
    #expect(device.all == ["swipe left Milk", "hold Milk", "hold Milk"])
  }

  @Test func iCloudIsOneWord() {
    func tree(_ title: String) -> UITree {
      UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: [ScriptDevice.el("text", title, y: 60)], capturedAtMs: 0, captureMs: 0)
    }
    #expect(TouchRules.liveSignIn(tree("Enable iCloud Syncing?")) != nil)
    #expect(TouchRules.liveSignIn(tree("iCloud")) == nil)        // a section title, not an account screen
    #expect(TouchRules.leadsOutside(ScriptDevice.el("button", "Sign in with X", y: 60)) != nil)
    #expect(TouchRules.leadsOutside(ScriptDevice.el("button", "Continue to checkout", y: 60)) == nil)
  }

  @Test func journeysMayStateHowTheyEnd() throws {
    let a = try DiscoveryFile.parse("criticalJourneys:\n  - Log in\n  - name: Submit the forms screen\n    ends: This button is active\n")
    #expect(a.criticalJourneys == [Journey(name: "Log in"), Journey(name: "Submit the forms screen", ends: ["This button is active"])])
  }

  @Test func aSettingsRootWithFamilyRowsIsAnIdentityScreen() {
    func row(_ ref: String, _ role: String, _ label: String) -> UIElement {
      UIElement(ref: ref, role: role, label: label, frame: Rect(x: 0, y: 100, width: 400, height: 44))
    }
    let tree = UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: [
      row("e1", "heading", "Settings"), row("e2", "button", "Finish Child Setup, Age 12 or younger"), row("e3", "button", "Connect to Family")], capturedAtMs: 0, captureMs: 0)
    #expect(TouchRules.liveSignIn(tree) != nil)
  }

  @Test func theFrameOfAFieldHoldingASecretIsPaintedOut() throws {
    let mask = ScreenMask(secrets: ["ada@example.com"])
    let tree = UITree(platform: .ios, screenSize: Point(x: 100, y: 200), elements: [
      UIElement(ref: "e1", role: "textField", label: "Email", value: "Ada@Example.com", frame: Rect(x: 10, y: 20, width: 40, height: 10)),
    ], capturedAtMs: 0, captureMs: 0)
    let shot = Screenshot(png: TestPicture.white(200, 400), pixelWidth: 200, pixelHeight: 400, scale: 2, captureMs: 0)
    let out = try #require(mask.picture(shot, tree: tree))
    #expect(TestPicture.red(out, x: 60, y: 50) == 0, "inside the field, frame × scale")
    #expect(TestPicture.red(out, x: 60, y: 100) == 255 && TestPicture.red(out, x: 150, y: 50) == 255)
    // A picture that cannot be edited is not sent; one with nothing to hide is sent as it is.
    let broken = Screenshot(png: Data([1]), pixelWidth: 1, pixelHeight: 1, scale: 1, captureMs: 0)
    #expect(mask.picture(broken, tree: tree) == nil)
    #expect(ScreenMask(secrets: []).picture(broken, tree: tree) == Data([1]))
  }
}
