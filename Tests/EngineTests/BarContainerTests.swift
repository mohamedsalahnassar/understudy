// A bar itself is not offered to the model as something to tap; what is in it is.
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct BarContainerTests {
  @Test func theBarIsNotOfferedAndItsButtonsAre() {
    var e = [ScriptDevice.el("other", "Toolbar", "Toolbar", y: 60), ScriptDevice.el("other", "Tab Bar", y: 800),
             ScriptDevice.el("button", "Preview", "eye", y: 60), ScriptDevice.el("other", "Search bar", y: 120),
             ScriptDevice.el("button", "Toolbar", y: 200)]
    for i in e.indices { e[i].ref = "e\(i + 1)" }
    let tree = UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: e, capturedAtMs: 0, captureMs: 0)
    #expect(ScreenNames.controls(tree).map(\.ref) == ["e3", "e4", "e5"])
  }
}
