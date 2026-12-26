// Trees shaped like DeviceKit's output for the WebdriverIO demo app (tab bar items are role "tab",
// text fields take their placeholder as label, React Native testIDs are identifiers).
import Foundation
import UnderstudyCore

func element(_ ref: String, _ role: String, _ label: String? = nil, id: String? = nil, value: String? = nil,
             _ frame: (Double, Double, Double, Double), enabled: Bool = true, children: [String] = []) -> UIElement {
  UIElement(ref: ref, role: role, label: label, identifier: id, value: value,
            frame: Rect(x: frame.0, y: frame.1, width: frame.2, height: frame.3), enabled: enabled, children: children)
}

func tree(_ elements: [UIElement]) -> UITree {
  UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: elements, capturedAtMs: 0, captureMs: 0)
}

let tabBar: [UIElement] = [
  element("t1", "tab", "Home", id: "Home", (0, 800, 67, 50)),
  element("t2", "tab", "Webview", id: "Webview", (67, 800, 67, 50)),
  element("t3", "tab", "Login", id: "Login", value: "selected", (134, 800, 67, 50)),
  element("t4", "tab", "Forms", id: "Forms", (201, 800, 67, 50)),
  element("t5", "tab", "Swipe", id: "Swipe", (268, 800, 67, 50)),
]

let loginScreen = tree([
  element("e1", "other", id: "Login-screen", (0, 59, 402, 730)),
  element("e2", "text", "Login / Sign up Form", (60, 90, 280, 30)),
  element("e3", "other", id: "button-login-container", (80, 140, 90, 40), children: ["e4"]),
  element("e4", "text", "Login", (90, 145, 70, 30)),
  element("e5", "other", id: "button-sign-up-container", (210, 140, 110, 40), children: ["e6"]),
  element("e6", "text", "Sign up", (220, 145, 90, 30)),
  element("e7", "textField", "Email", id: "input-email", (40, 220, 320, 40)),
  element("e8", "secureTextField", "Password", id: "input-password", (40, 280, 320, 40)),
  element("e9", "button", "LOGIN", id: "button-LOGIN", (100, 380, 200, 50)),
] + tabBar)

let signupScreen = tree(loginScreen.elements.filter { $0.ref != "e9" } + [
  element("e10", "secureTextField", "Confirm password", id: "input-repeat-password", (40, 340, 320, 40)),
  element("e11", "button", "SIGN UP", id: "button-SIGN UP", (100, 420, 200, 50)),
])

let formsScreen = tree([
  element("f1", "other", id: "Forms-screen", (0, 59, 402, 730)),
  element("f2", "text", "Form components", (60, 80, 280, 30)),
  element("f3", "text", "Input field:", (30, 130, 200, 20)),
  element("f4", "textField", "Type something", id: "text-input", value: "Hello, this is a demo app", (30, 155, 340, 40)),
  element("f5", "text", "Hello, this is a demo app", id: "input-text-result", (40, 230, 300, 35)),
  element("f6", "switch", id: "switch", value: "0", (30, 300, 50, 30)),
  element("f7", "text", "Click to turn the switch ON", id: "switch-text", (90, 305, 280, 20)),
  element("f8", "button", "Active", id: "button-Active", (40, 500, 125, 50)),
  element("f9", "button", "Inactive", id: "button-Inactive", (180, 500, 125, 50), enabled: false),
] + tabBar)

let successAlert = tree([
  element("a1", "text", "Success", (100, 360, 200, 24)),
  element("a2", "text", "You are logged in!", (100, 395, 200, 20)),
  element("a3", "button", "OK", (100, 440, 200, 44)),
])
