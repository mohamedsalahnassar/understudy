// Regressions found while exploring six open-source apps (docs/benchmarks.md).
import Foundation
import Testing
import UnderstudyCore
@testable import Engine

private func el(_ role: String, _ label: String?, x: Double = 20, y: Double, w: Double = 300, h: Double = 40, value: String? = nil) -> UIElement {
  UIElement(ref: "?", role: role, label: label, value: value, frame: Rect(x: x, y: y, width: w, height: h))
}
private func tree(_ e: [UIElement], _ p: Platform = .ios) -> UITree {
  var e = e
  for i in e.indices { e[i].ref = "e\(i + 1)" }
  return UITree(platform: p, screenSize: Point(x: 402, y: 874), elements: e, capturedAtMs: 0, captureMs: 0)
}
private let none = ScreenMask(secrets: [])

@Suite struct SixAppFixTests {
  // Clendar: iOS 27 asks for the calendar as a question.
  @Test func theCalendarQuestionOfIOS27IsTheCalendar() {
    func prompt(_ title: String) -> UITree { tree([el("text", title, x: 60, y: 330, w: 280), el("button", "Allow Full Access", x: 60, y: 420, w: 280), el("button", "Don’t Allow", x: 60, y: 470, w: 280)]) }
    let t = prompt("Allow “Clendar” to access your calendar?")
    #expect(PermissionPrompts.read(t)?.kind == .calendar)
    #expect(PermissionPrompts.grant(in: t, appId: "a", requester: nil, appName: "Clendar")?.label == "Allow Full Access")
    #expect(PermissionPrompts.grant(in: t, appId: "a", requester: nil, appName: "Other") == nil)
    #expect(PermissionPrompts.read(prompt("Allow “Clendar” to access your Health data?")) == nil)
  }

  // NetNewsWire: "Star Article" became "Selected - Star Article".

  // NetNewsWire: "On My iPhone 406 unread" was the proof that a folder is kept.

  // A search among what the app lists by itself.
  private func results(_ rows: [String], _ query: String?) -> UITree {
    tree([el("searchField", "Search", y: 100, value: query)] + rows.enumerated().map { el("button", $1, y: 200 + Double($0) * 60) })
  }

  // Openreads: the dots under the pages were offered as a button.
  @Test func pageDotsAreNotOfferedToTheModel() {
    let t = tree([el("text", "Welcome", y: 100), el("button", nil, x: 150, y: 820, w: 96, h: 12), el("button", nil, x: 320, y: 800, w: 50, h: 50)], .android)
    #expect(ScreenNames.controls(t).filter { $0.role == "button" }.compactMap(\.label) == ["unnamed button, bottom right"])
  }

  // Tasks.org: its main screen names nothing, and that is not another app.

  // Loop: past a welcome page "redo" was refused without a word.

  // MoodSnap: the Health sheet as the whole-screen reader gives it, and what the system says after it was refused.
  @Test func healthAccessIsAlwaysRefused() {
    var cell = el("cell", nil, y: 350); cell.identifier = "UIA.Health.AuthSheet.AllCategoryButton"
    let rows = (0..<30).map { el("switch", "Topic \($0)", y: 400 + Double($0) * 50) }
    let sheet = tree([el("text", "Health Access", y: 26), el("text", "Allow “MoodSnap” to access your Health data?", y: 211), cell] + rows
      + [el("text", "Don’t Allow", x: 0, y: 70, w: 91), el("text", "Allow", x: 0, y: 70, w: 43)])
    #expect(DiscoveryPrompt(sheet)?.refuse?.label == "Don’t Allow")
    #expect(PermissionPrompts.read(sheet) == nil)
    #expect(PermissionPrompts.grant(in: sheet, appId: "a", requester: nil, appName: "MoodSnap") == nil)
    #expect(Popup(sheet)?.isSystem == true)
    let notice = tree([el("text", "Health Access", x: 60, y: 380, w: 280), el("text", "You can turn on health data categories later in the Health app.", x: 60, y: 420, w: 280), el("button", "OK", x: 60, y: 470, w: 280)])
    #expect(DiscoveryPrompt(notice)?.refuse?.label == "OK")
    let own = tree([el("text", "Saved", x: 60, y: 380, w: 280), el("button", "OK", x: 60, y: 470, w: 280)])
    #expect(DiscoveryPrompt(own) == nil, "a message of the app is not the system's")
  }

  // Openreads: every page of the tour has the same title and layout; one swipe must not be the last.

}
