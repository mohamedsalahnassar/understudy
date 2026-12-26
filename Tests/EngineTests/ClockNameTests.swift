import Foundation
@testable import ModelKit
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct ClockNameTests {
  private let now = Date(timeIntervalSince1970: 1_798_000_000)
  private func row(_ label: String, _ id: String? = nil, ref: String = "e1", y: Double = 100) -> UIElement {
    UIElement(ref: ref, role: "button", label: label, identifier: id, frame: Rect(x: 20, y: y, width: 350, height: 44))
  }
  private func tree(_ rows: [UIElement]) -> UITree {
    UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: rows.enumerated().map { i, r in
      var r = r; r.ref = "e\(i + 1)"; r.frame.y = 100 + Double(i) * 60; return r
    }, capturedAtMs: 0, captureMs: 0)
  }
  private let label = "Expense, AED 1.00, made at 3:27\u{202F}PM"
  private let rest = "Expense, AED 1.00, made at"
  private func stable(_ t: UITree, _ id: String? = nil, _ l: String? = nil) -> String? {
    ScreenNames.stableName(ElementKey(row(l ?? label, id)), in: t, now: now)
  }

  @Test func aSteadyIdentifierElseThePartWithoutTheTime() {
    #expect(stable(tree([row(label, "entry-row")]), "entry-row") == "entry-row")
    #expect(stable(tree([row(label)])) == rest)
    #expect(stable(tree([row("Added 15:27")]), nil, "Added 15:27") == "Added")
    #expect(ScreenNames.stableName(ElementKey(row("Expense, AED 1.00")), in: tree([]), now: now) == nil, "no time, nothing changes")
  }

  @Test func anIdentifierSharedOrMadeFromTheTimeAndAPartSharedAreNotUsed() {
    // Every row carries the same identifier; another's time differs only.
    #expect(stable(tree([row(label, "row"), row("Income, AED 5.00, made at 9:10 AM", "row")]), "row") == rest)
    for id in ["entry.1527", "entry-15-27", "t327"] { #expect(stable(tree([row(label, id)]), id) == rest) }
    // Two rows that differ only in the time: no part names one of them.
    let twins = tree([row(label), row("Expense, AED 1.00, made at 4:02 PM")])
    #expect(stable(twins) == nil)
    #expect(stable(tree([row(label), row(rest)])) == nil, "a control is already called that")
    #expect(stable(tree([row("3:27 PM")]), nil, "3:27 PM") == nil)
  }

  @Test func replayFindsTheRowByTheRestOfItsNameOnlyWhenItIsTheOnlyOne() {
    let later = tree([row("Expense, AED 1.00, made at 8:05 AM"), row("Expense, AED 2.00, made at 8:05 AM")])
    #expect(HeuristicDecider.findTap(rest, kind: nil, quoted: true, in: later)?.ref == "e1")
    #expect(HeuristicDecider.findTap("Expense, AED 1.00", kind: nil, quoted: true, in: later) == nil, "a part of the rest is not enough")
    #expect(HeuristicDecider.findTap("made at", kind: nil, quoted: true, in: later) == nil)
    #expect(HeuristicDecider.findTap(rest, kind: nil, quoted: false, in: later) == nil)
    let twins = tree([row("Expense, AED 1.00, made at 8:05 AM"), row("Expense, AED 1.00, made at 9:00 AM")])
    #expect(HeuristicDecider.findTap(rest, kind: nil, quoted: true, in: twins) == nil, "never one of two silently")
    #expect(HeuristicDecider.findTap(label, kind: nil, quoted: true, in: later) == nil, "a name with its time still means that row")
  }

}
