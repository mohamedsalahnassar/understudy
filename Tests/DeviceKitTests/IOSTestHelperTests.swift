import Foundation
import Testing
import UnderstudyCore
@testable import DeviceKit

private func element(_ role: String, _ label: String?, _ x: Double, _ y: Double, _ w: Double, _ h: Double, id: String? = nil) -> UIElement {
  UIElement(ref: "", role: role, label: label, identifier: id, frame: Rect(x: x, y: y, width: w, height: h))
}

@Suite struct IOSTestHelperTests {
  @Test func theSameControlIsFoundAgain() {
    let now = [element("button", "Cancel", 20, 90, 78, 36, id: "newHabit.cancel"), element("button", "Save", 320, 90, 62, 36)]
    #expect(SimulatorApp.match(element("button", "Cancel", 20, 82, 78, 36, id: "newHabit.cancel"), in: now)?.frame.y == 90)
    #expect(SimulatorApp.match(element("button", "Save", 320, 82, 62, 36), in: now)?.label == "Save")
    #expect(SimulatorApp.match(element("button", "Done", 320, 82, 62, 36), in: now) == nil)
  }

  /// Some apps name none of their bar buttons.
  @Test func aButtonWithoutANameIsFoundOnlyWhereItWas() {
    let now = [element("button", nil, 24, 73, 28, 22), element("button", "Edit", 77, 73, 28, 22)]
    #expect(SimulatorApp.match(element("button", nil, 24, 73, 28, 22), in: now)?.frame.x == 24)
    #expect(SimulatorApp.match(element("button", nil, 77, 73, 28, 22), in: now) == nil, "the nearest other button is not the one")
  }

  /// A helper that has ended, or will not end, never keeps a program that is quitting alive.
  @Test func waitingForAHelperToEndIsBounded() throws {
    func start(_ seconds: String) throws -> Process {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = [seconds]
      try p.run()
      return p
    }
    let short = try start("0.1"), long = try start("30")
    defer { long.terminate() }
    #expect(IOSTestHelper.ended(short, within: 5))
    #expect(IOSTestHelper.ended(short, within: 0))
    #expect(!IOSTestHelper.ended(long, within: 0.2))
  }

  @Test func aFieldIsTouchedWhereNothingLiesOverIt() {
    let field = Rect(x: 32, y: 795, width: 165, height: 24), form = Rect(x: 0, y: 0, width: 402, height: 874), text = Rect(x: 34, y: 797, width: 80, height: 20)
    #expect(SimulatorApp.freeSpot(in: field, among: [form, text]) == Point(x: 189, y: 811))
    #expect(SimulatorApp.freeSpot(in: field, among: [form, text, Rect(x: 180, y: 790, width: 40, height: 40)]) == Point(x: 114.5, y: 811))
    #expect(SimulatorApp.freeSpot(in: field, among: [Rect(x: 0, y: 700, width: 190, height: 200), Rect(x: 185, y: 780, width: 90, height: 90)]) == nil)
  }
}
