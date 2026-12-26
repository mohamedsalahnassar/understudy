// Permission prompts are refused and discovery goes on. The Android tree is shaped like the one recorded from
// Android's permission dialog, the iOS one like a simulator alert.
import Foundation
import Testing
import UnderstudyCore
@testable import Engine

private func tree(_ platform: Platform, _ elements: [UIElement]) -> UITree {
  var e = elements
  for i in e.indices { e[i].ref = "e\(i + 1)" }
  return UITree(platform: platform, screenSize: Point(x: 402, y: 874), elements: e, capturedAtMs: 0, captureMs: 0)
}

private let el = ScriptDevice.el

private let androidDialog = tree(.android, [
  el("text", "Allow Notes to send you notifications?", "permission_message", 40, 420, 320, 40, nil),
  el("button", "Allow", "permission_allow_button", 40, 480, 320, 48, nil),
  el("button", "Don’t allow", "permission_deny_button", 40, 536, 320, 48, nil),
])

private let iosAlert = [
  el("text", "“Kado” Would Like to Access Your Location", nil, 60, 330, 280, 50, nil),
  el("button", "Allow Once", nil, 60, 420, 280, 44, nil),
  el("button", "Allow While Using App", nil, 60, 470, 280, 44, nil),
  el("button", "Don’t Allow", nil, 60, 520, 280, 44, nil),
]

@Suite struct DiscoveryPromptTests {
  @Test func theRefusingButtonIsTaken() {
    #expect(DiscoveryPrompt(androidDialog)?.refuse?.identifier == "permission_deny_button")
    #expect(DiscoveryPrompt(tree(.ios, iosAlert))?.refuse?.label == "Don’t Allow")
  }

  @Test func theAndroidDialogIsReadByIdentifierNotByLanguage() {
    var german = androidDialog
    german.elements[1].label = "Zulassen"; german.elements[2].label = "Nicht zulassen"
    #expect(DiscoveryPrompt(german)?.refuse?.label == "Nicht zulassen")
  }

  @Test func nothingThatGrantsIsEverTaken() {
    var only = androidDialog
    only.elements.removeAll { $0.identifier == "permission_deny_button" }
    #expect(DiscoveryPrompt(only) != nil)
    #expect(DiscoveryPrompt(only)?.refuse == nil)
    let consentOnly = tree(.ios, Array(iosAlert.prefix(3)))
    #expect(DiscoveryPrompt(consentOnly)?.refuse == nil)
  }

  @Test func theAppsOwnScreensAreNoPrompt() {
    #expect(DiscoveryPrompt(tree(.ios, [el("text", "Settings", nil, 16, 100, 200, 40, nil), el("button", "Cancel", nil, 16, 60, 80, 36, nil)])) == nil)
    #expect(DiscoveryPrompt(tree(.android, [el("button", "Allow", "allow_button", 16, 400, 80, 36, nil)])) == nil)
  }

  private func app() -> ScriptDevice {
    ScriptDevice(layout: { s in
      switch s.screen {
      case "prompt": iosAlert
      case "next": [el("text", "Reminder saved", nil, 20, 100, 200, 40, nil), el("button", "Details", nil, 20, 200, 200, 40, nil)]
      default: [el("text", "Notes", nil, 20, 100, 200, 40, nil), el("button", "Add reminder", nil, 20, 200, 200, 40, nil),
                el("button", "About", nil, 20, 300, 200, 40, nil)]
      }
    }, handle: { s, tap in
      switch tap {
      case "Add reminder": s.screen = "prompt"
      case "Don’t Allow": s.screen = "next"
      case "About": s.screen = "next"
      default: break
      }
    })
  }

}
