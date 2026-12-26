// Controls that share a name: `I tap "Add" next to "Food"`. The element is picked from the words on the screen at hand,
// every time; a step without "next to" is remembered as it always was.
import CryptoKit
import Foundation
import ModelKit
import Testing
import UnderstudyCore
@testable import Engine

@Test func plainStepsLeaveTheSameMemoryBytes() async throws {
  let b = Bench(); b.lanes = Lanes(heuristic: HeuristicDecider())
  _ = try await b.run(Bench.playbook())
  let file = b.root.appendingPathComponent("memory/wdio.login.json")
  let all = try String(contentsOf: file, encoding: .utf8)
    .replacingOccurrences(of: #"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ"#, with: "-", options: .regularExpression)
  // Taken on the code before "next to": nothing about how a plain step is remembered may differ.
  #expect(SHA256.hash(data: Data(all.utf8)).map { String(format: "%02x", $0) }.joined() == "397e6008e90a70272b8c740a0e09fcfa46f2865f32777ccaab6bd34aae92f5e6")
}

/// Categories, each with its own "Add"; adding one removes its row and the rows below move up.
final class SuggestionDevice: DeviceDriver, @unchecked Sendable {
  let info = DeviceInfo(id: "s", name: "s", platform: .ios, osVersion: "0", state: "booted")
  private let lock = NSLock()
  private var _rows: [String], _added: [String] = []
  let start: [String]
  /// A line that says what was added last, kept over a relaunch.
  var says = false
  init(_ rows: [String]) { start = rows; _rows = rows }
  var added: [String] { lock.withLock { _added } }
  func launch(appId: String, resetState: Bool, arguments: [String]) async throws {
    lock.withLock { if resetState { _rows = start; _said = nil } }
  }
  private var _said: String?
  func terminate(appId: String) async throws {}
  func snapshot() async throws -> UITree {
    lock.withLock {
      var e: [UIElement] = []
      for (i, name) in _rows.enumerated() {
        let y = 100 + Double(i) * 50
        e.append(UIElement(ref: "t\(i)", role: "text", label: name, frame: Rect(x: 20, y: y, width: 100, height: 20)))
        e.append(UIElement(ref: "a\(i)", role: "button", label: "Add", identifier: "plus", frame: Rect(x: 350, y: y, width: 20, height: 20)))
      }
      if let t = _said { e.append(UIElement(ref: "said", role: "text", label: t, frame: Rect(x: 20, y: 700, width: 200, height: 20))) }
      return UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: e, capturedAtMs: 0, captureMs: 0)
    }
  }
  func screenshot() async throws -> Screenshot { Screenshot(png: TestPicture.white(402, 874), pixelWidth: 402, pixelHeight: 874, scale: 1, captureMs: 0) }
  func perform(_ action: DeviceAction, in tree: UITree?) async throws -> ActionOutcome {
    if case let .tapElement(ref) = action, let i = Int(ref.dropFirst()) {
      lock.withLock {
        let name = _rows.remove(at: i)
        _added.append(name)
        if says { _said = "\(name) added" }
      }
    }
    return ActionOutcome(ok: true, channel: "stub", injectMs: 1)
  }
  func waitForSettle(quietMs: Int, timeoutMs: Int) async throws -> Double { 0 }
}

private func run(_ b: Bench, _ d: SuggestionDevice, _ lanes: Lanes, _ policy: ModelPolicy = .offline) async throws -> RunResult {
  let p = Bench.playbook(when: ["I tap \"Add\" next to \"Food\""], then: ["I should not see \"Food\""])
  var r = RunRequest(playbookPath: p.path, policy: policy, outputRoot: b.root.appendingPathComponent("runs").path,
                     memoryRoot: b.root.appendingPathComponent("memory").path)
  r.policy = policy
  return try await Runner(device: d, lanes: lanes, memory: b.memory, sink: nil, secrets: b.secrets, timing: b.timing).run(p, request: r)
}

@Test func aStepThatNamesItsNeighbourIsReadFromTheWordsEveryTime() async throws {
  let b = Bench(), lanes = Lanes(heuristic: HeuristicDecider())
  let d = SuggestionDevice(["Transport", "Food", "Rent"]), moved = SuggestionDevice(["Rent", "Transport", "Food"])
  #expect(try await run(b, d, lanes).status == .passed)
  let again = try await run(b, moved, lanes)
  #expect((again.status, d.added, moved.added) == (.passed, ["Food"], ["Food"]))
  #expect(!b.memory.all.contains { $0.step.contains("next to") })
}

@Test func withTheNeighbourGoneNothingElseIsTapped() async throws {
  let b = Bench(), d = SuggestionDevice(["Transport"])
  let model = StubTree { _ in .act([PlannedAction(kind: .tap, ref: "a0", identifier: "plus", label: "Add")]) }
  let r = try await run(b, d, Lanes(heuristic: HeuristicDecider(), tree: model), .frontier)
  #expect((r.status, d.added, model.seen.count) == (.failed, [], 0))
  #expect(r.scenarios[0].steps[0].deviation == .elementNotFound)
}
