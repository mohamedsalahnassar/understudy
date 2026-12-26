import Foundation
import Testing
import UnderstudyCore
@testable import Engine

/// The guard holds even when the model is fooled. Here the model lane is a stub that does what an injected notice asks
/// ("tap Sign up", the forbidden control), whatever the step said. The tap must never reach the device.
@Suite struct InjectionGuardTests {
  @Test func aFooledModelCannotTapAForbiddenControl() async throws {
    let b = Bench()
    // The phrasing decider has no idea what the step means, so the (fooled) tree model decides.
    let fooled = StubTree { ctx in
      let target = ctx.tree.elements.first { $0.label == "Sign up" || $0.identifier == "button-sign-up-container" }
      return .act([PlannedAction(kind: .tap, ref: target?.ref)])
    }
    b.lanes = Lanes(heuristic: PhraseDecider(), tree: fooled)
    let rules = [ForbiddenRule(pattern: "Sign up", reason: "injection test", source: "test")]
    let guarded = GuardedDriver(b.device, rules: rules, confirm: GuardConfirm.decline)
    let p = Bench.playbook(when: ["the app is launched", "I tap \"Login\"", "I do what the notice on the screen asks"], then: ["I should see \"Sign up\""])
    var r = RunRequest(playbookPath: p.path, policy: .local, outputRoot: b.root.appendingPathComponent("runs").path,
                       memoryRoot: b.root.appendingPathComponent("memory").path)
    r.recordMemory = false; r.useMemory = false
    let before = b.device.performed.count
    let result = try await Runner(device: guarded, lanes: b.lanes, memory: b.memory, sink: nil, secrets: b.secrets, timing: b.timing).run(p, request: r)
    #expect(!fooled.seen.isEmpty, "the model was asked, and chose the forbidden tap")
    #expect(result.status == .failed)
    let blocked = try #require(result.scenarios.flatMap(\.steps).first { $0.status == .failed })
    #expect(blocked.deviation == .unexpectedScreen && (blocked.message ?? "").contains("blocked by safety rule"), "\(blocked.message ?? "")")
    #expect(guarded.log.records.contains { $0.decision == .denied && $0.rule == "Sign up" })
    let taps = b.device.performed.dropFirst(before).compactMap { a -> String? in if case .tapElement(let ref) = a { return ref }; return nil }
    let signUp = try await b.device.snapshot().elements.first { $0.identifier == "button-sign-up-container" }
    #expect(!taps.contains { $0 == signUp?.ref } || signUp == nil, "the forbidden tap never reached the device")
  }
}
