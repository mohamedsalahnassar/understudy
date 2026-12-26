// A permission is granted only when the questionnaire lists it and the prompt is certainly the system's, for the
// app under test, about that one kind.
import Foundation
import Testing
import UnderstudyCore
@testable import Engine

private let el = ScriptDevice.el

private func tree(_ platform: Platform, _ elements: [UIElement]) -> UITree {
  var e = elements
  for i in e.indices { e[i].ref = "e\(i + 1)" }
  return UITree(platform: platform, screenSize: Point(x: 402, y: 874), elements: e, capturedAtMs: 0, captureMs: 0)
}

private func android(_ message: String, _ buttons: [String] = ["permission_allow_button", "permission_deny_button"]) -> UITree {
  tree(.android, [el("text", message, "permission_message", 40, 420, 320, 40, nil)]
    + buttons.enumerated().map { el("button", $1, $1, 40, 480 + Double($0) * 56, 320, 48, nil) })
}

private func ios(_ title: String, _ buttons: [String] = ["Don’t Allow", "Allow"], id: String? = nil) -> UITree {
  tree(.ios, [el("text", title, id, 60, 330, 280, 50, nil)] + buttons.enumerated().map { el("button", $1, nil, 60, 420 + Double($0) * 50, 280, 44, nil) })
}

private func grant(_ t: UITree, requester: String? = "a.notes", name: String? = "Notes") -> String? {
  PermissionPrompts.grant(in: t, appId: "a.notes", requester: requester, appName: name).map { $0.identifier ?? $0.label ?? "" }
}

@Suite struct PermissionTests {
  @Test func theNarrowestButtonIsTaken() {
    #expect(grant(android("Allow Notes to send you notifications?")) == "permission_allow_button")
    #expect(grant(android("Allow Notes to access this device’s location?",
                          ["permission_allow_foreground_only_button", "permission_allow_one_time_button", "permission_deny_button"]))
      == "permission_allow_foreground_only_button")
    #expect(grant(android("Allow Notes to access photos and videos on this device?",
                          ["permission_allow_selected_button", "permission_allow_all_button", "permission_deny_button"])) == "permission_allow_all_button")
    #expect(grant(ios("“Notes” Would Like to Send You Notifications")) == "Allow")
    #expect(grant(ios("Allow “Notes” to use your location?", ["Allow Once", "Allow While Using App", "Don’t Allow"])) == "Allow While Using App")
  }

  @Test func theKindIsReadFromTheWholeSentence() {
    #expect(PermissionPrompts.read(android("Allow Notes to take pictures and record video?"))?.kind == .camera)
    #expect(PermissionPrompts.read(ios("“Notes” Would Like to Access Your Contacts", id: "kTCCServiceAddressBook-alert"))?.kind == .contacts)
  }

  /// Android 17's words for the contacts group, which covers the account list too.
  @Test func theContactsGroupWithItsAccountsIsContacts() {
    #expect(PermissionPrompts.read(android("Allow Notes to access contacts and accounts on this device?"))?.kind == .contacts)
  }

  @Test func anythingNotCertainIsNotGranted() {
    // Two kinds, unclear or unknown wording, another language, a wider grant only.
    for m in ["Allow Notes to access photos, media, and files on your device?", "Allow Notes to make and manage phone calls?",
              "Allow Notes to access your contacts and record audio?", "Notes darf Benachrichtigungen senden?",
              "Allow Notes to access this device’s location all the time?", "Do you want to send you notifications?"] {
      #expect(grant(android(m)) == nil, "\(m)")
    }
    for t in ["“Notes” Would Like to Access the Camera and the Microphone", "Allow “Notes” to track your activity across other companies’ apps and websites?",
              "“Notes” Would Like to Access Your Health Data", "Notes möchte dir Mitteilungen senden", "Allow Notes to send notifications?"] {
      #expect(grant(ios(t)) == nil, "\(t)")
    }
    // The service the alert names disagrees with its words.
    #expect(grant(ios("“Notes” Would Like to Access the Camera", id: "kTCCServiceAddressBook-alert")) == nil)
    // "Always" is never chosen, and a button we don't know means we don't know the prompt.
    #expect(grant(android("Allow Notes to access this device’s location?", ["permission_allow_always_button", "permission_deny_button"])) == nil)
    #expect(grant(ios("Allow “Notes” to use your location?", ["Don’t Allow", "Change to Always Allow"])) == nil)
    // Nothing that refuses: not a shape we know.
    #expect(grant(android("Allow Notes to record audio?", ["permission_allow_button"])) == nil)
    #expect(grant(ios("“Notes” Would Like to Access the Camera", ["Allow"])) == nil)
  }

  @Test func onlyForTheAppUnderTest() {
    let t = android("Allow Notes to send you notifications?")
    #expect(grant(t, requester: "com.other.app") == nil)
    #expect(grant(t, requester: nil) == nil)
    let i = ios("“Maps” Would Like to Send You Notifications")
    #expect(grant(i) == nil)
    #expect(grant(ios("“Notes” Would Like to Send You Notifications"), name: nil) == nil)
  }

  @Test func theAppsOwnLookAlikeIsNotGranted() {
    // The app's own pre-prompt: no system identifiers, not the system's sentence.
    #expect(grant(tree(.android, [el("text", "Allow Notes to send you notifications?", nil, 40, 420, 320, 40, nil),
                                  el("button", "Allow", "allow", 40, 480, 320, 48, nil), el("button", "Don’t allow", "deny", 40, 536, 320, 48, nil)])) == nil)
    #expect(grant(ios("Notes would like to send you notifications", ["Not Now", "Allow"])) == nil)
  }

  @Test func theListIsValidated() throws {
    #expect(PermissionKind.problem([]) == nil)
    #expect(PermissionKind.problem(["camera", "local-network"]) == nil)
    #expect(PermissionKind.problem(["cam"])?.contains("unknown permission \"cam\"") == true)
    #expect(PermissionKind.problem(["cam"])?.contains("notifications, camera") == true)
    #expect(PermissionKind.problem(["tracking"])?.contains("\"tracking\" is never allowed") == true)
    var a = DiscoveryAnswers()
    a.allowedPermissions = ["health"]
    #expect(throws: (any Error).self) { try DiscoveryFile.validate(a, file: "discovery.yaml") }
  }

  private func app() -> ScriptDevice {
    let d = ScriptDevice(layout: { s in
      switch s.screen {
      case "prompt": [el("text", "“Notes” Would Like to Send You Notifications", nil, 60, 330, 280, 50, nil),
                      el("button", "Don’t Allow", nil, 60, 420, 280, 44, nil), el("button", "Allow", nil, 60, 470, 280, 44, nil)]
      case "next": [el("text", "Reminder saved", nil, 20, 100, 200, 40, nil)]
      default: [el("text", "Notes", nil, 20, 100, 200, 40, nil), el("button", "Add reminder", nil, 20, 200, 200, 40, nil)]
      }
    }, handle: { s, tap in
      switch tap {
      case "Add reminder": s.screen = "prompt"
      case "Allow", "Don’t Allow": s.screen = "next"
      default: break
      }
    })
    d.displayName = "Notes"
    return d
  }
}
