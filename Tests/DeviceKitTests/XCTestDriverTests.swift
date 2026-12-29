import Foundation
import Testing
import UnderstudyCore
@testable import DeviceKit

private let phone = Point(x: 402, y: 874)
private func node(_ type: Int, _ parent: Int, _ label: String? = nil, id: String? = nil, value: String? = nil, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ more: [String: Any] = [:]) -> XCNode {
  var d: [String: Any] = ["t": type, "p": parent, "x": x, "y": y, "w": w, "h": h]
  d["l"] = label; d["i"] = id; d["v"] = value
  return XCNode(d.merging(more) { $1 })
}

@Test func aSplashPictureIsNotTheFirstScreen() {
  func tree(_ e: UIElement...) -> UITree { UITree(platform: .ios, screenSize: phone, elements: e, capturedAtMs: 0, captureMs: 0) }
  let splash = UIElement(ref: "x1", role: "image", identifier: "SplashScreenLegacy", frame: Rect(x: 0, y: 0, width: 402, height: 874))
  #expect(XCTestDriver.isLaunchPicture(tree(splash)))
  #expect(!XCTestDriver.isLaunchPicture(tree(splash, UIElement(ref: "x2", role: "text", label: "Welcome", frame: Rect(x: 0, y: 80, width: 90, height: 20)))))
  #expect(!XCTestDriver.isLaunchPicture(tree(UIElement(ref: "x2", role: "button", frame: Rect(x: 0, y: 80, width: 90, height: 20)))))
}

@Test func whetherTheScreenIsTheApps() {
  let home = "com.apple.springboard"
  func absence(_ front: String?, prompt: Bool = false, _ state: Int?, app: String = "a.b") -> AppAbsence? { XCTestDriver.absence(of: app, front: front, prompt: prompt, state: state) }
  #expect(absence("a.b", 4) == nil)
  #expect(absence(home, 1) == .notRunning)
  #expect(absence(home, 3) == .inBackground && absence("", 3) == .inBackground)
  #expect(absence(home, prompt: true, 4) == nil && absence(home, prompt: true, 3) == nil)      // a permission prompt over the app
  #expect(absence(home, prompt: true, 1) == .notRunning)                                       // the app has stopped behind it
  #expect(absence(home, 4, app: home) == nil && absence(nil, nil) == nil)
}

@Test func theProcessOfTheApp() {
  #expect(XCTestDriver.pid(inLaunch: "dev.fixture.shop: 98449\n") == 98449)
  #expect(XCTestDriver.pid(inLaunch: "") == nil)
  let list = "PID\tStatus\tLabel\n-\t0\tcom.apple.x\n12\t0\tUIKitApplication:a.b.c[884f][rb-legacy]\n96923\t0\tUIKitApplication:a.b[884f][rb-legacy]\n"
  #expect(XCTestDriver.pid(of: "a.b", inList: list) == 96923)
  #expect(XCTestDriver.pid(of: "a", inList: list) == nil)
}

@Test func theTreeHasWhatAPersonSees() throws {
  let nodes = [
    node(1, -1, nil, 0, 0, 402, 874),                                                    // a box without a name is left out
    node(48, 0, "Welcome", 20, 80, 200, 30),
    node(50, 0, id: "password", value: "Password", 20, 150, 300, 40, ["hint": "Password"]),   // shows its hint: it is empty
    node(48, 0, "Below the fold", 20, 1200, 200, 30),
    node(22, 0, "Tab Bar", 0, 790, 402, 84),
    node(9, 4, "Home", 0, 796, 200, 42, ["sel": true]),
    node(9, 4, "Menu", 200, 796, 200, 42),
    node(9, 0, nil, 20, 300, 100, 40),                                                    // named by what is in it
    node(48, 7, "Save", 30, 305, 80, 30),
  ]
  let (tree, origin) = XCTree.build(nodes, screen: phone)
  func find(_ label: String) throws -> UIElement { try #require(tree.first { $0.label == label }) }
  #expect(!tree.contains { $0.label == "Below the fold" })
  let password = try find("Password")
  #expect(password.role == "secureTextField" && password.value == nil && password.identifier == "password")
  #expect(try find("Home").role == "tab" && find("Home").value == "selected")
  #expect(try find("Menu").role == "tab" && find("Menu").value != "selected")
  let save = try find("Save")
  #expect(save.role == "button" && origin[save.ref] == 7)
  #expect(tree.filter { $0.label == "Save" }.count == 1)
}

@Test func oneProcessForEachSimulator() async throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent("claim-" + UUID().uuidString)
  let a = IOSTestHelper(udid: "X", allow: {}), b = IOSTestHelper(udid: "X", allow: {})
  try await a.claim(within: 0, file: file)
  try await a.claim(within: 0, file: file)
  let refused = await #expect(throws: UnderstudyError.self) { try await b.claim(within: 200, file: file) }
  #expect(refused?.message.contains("process \(getpid())") == true)
  a.unclaim()
  try await b.claim(within: 0, file: file)
  b.unclaim()
}

@Test func aRowKeepsTheNameItsAppGaveIt() {
  let tree = XCTree.build([
    node(1, -1, "Recipe: Soup. Ingredients: Water", 0, 200, 402, 90),
    node(48, 0, "Soup", 20, 210, 200, 30), node(48, 0, "Water", 20, 245, 200, 30),
    node(1, -1, "Soup, Water", 0, 300, 402, 90),                                          // only repeats what is in it
    node(48, 3, "Soup", 20, 310, 200, 30), node(48, 3, "Water", 20, 345, 200, 30),
  ], screen: phone).elements
  #expect(tree.filter { $0.role == "other" }.map(\.label) == ["Recipe: Soup. Ingredients: Water"])
  #expect(tree.filter { $0.role == "text" }.count == 4)
}

@Test func aFilledFieldIsNotTheEmptyRowBelow() {
  func field(_ ref: String, _ label: String?, _ value: String?, _ y: Double) -> UIElement {
    UIElement(ref: ref, role: "textField", label: label, value: value, frame: Rect(x: 32, y: y, width: 165, height: 24))
  }
  let before = field("x1", "Spaghetti", nil, 759)
  let after = [field("x1", nil, "Saffron", 759), field("x3", "Spaghetti", nil, 815)]
  #expect(XCTestDriver.find(before, in: after)?.ref == "x1")
  #expect(XCTestDriver.holders(of: "Saffron", in: after) == 1)
}

@Test func onlySingleLineFieldsGetTheirTextSet() {
  func field(_ extra: [String: Any]) -> Bool { node(49, -1, nil, 0, 0, 100, 30, extra).takesText }
  #expect(field(["c": "UITextField"]) && field(["c": "RCTUITextField"]))
  #expect(!field(["c": "UITextView"]) && !field([:]))
}

@Test func aSwitchIsTouchedOnTheSwitch() {
  let nodes = [
    node(1, -1, nil, 0, 0, 402, 874),
    node(40, 0, "Notifications", value: "1", 20, 180, 362, 28), node(40, 1, nil, value: "1", 319, 180, 63, 28),   // SwiftUI: the row, and the real one in it
    node(40, 0, "Dark mode", value: "0", 20, 240, 362, 30),
    node(40, 0, nil, id: "plain", value: "0", 300, 300, 51, 31),
  ]
  #expect(XCTree.knobs(nodes) == [1: Point(x: 350.5, y: 194), 3: Point(x: 354, y: 255)])
}
