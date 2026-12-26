import Foundation
import Testing
import UnderstudyCore
@testable import Engine

/// The repository's own playbooks, through the same path the app uses, with the real heuristic lane.
@Suite struct PlaybookRunTests {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("engine-playbooks-\(UUID().uuidString)")
  static let playbooks = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("playbooks/wdio")

  func run(_ name: String, zeroCalls: Bool = false) async throws -> RunResult {
    let r = RunRequest(playbookPath: Self.playbooks.appendingPathComponent(name + Brand.playbookExtension).path, policy: .offline,
                       outputRoot: root.appendingPathComponent("runs").path, memoryRoot: root.appendingPathComponent("memory").path, expectZeroModelCalls: zeroCalls)
    return try await RunSession.execute(r, provider: SimulatedDeviceProvider(), timing: Bench.shortWindows)
  }
  func why(_ r: RunResult) -> Comment { "\(r.scenarios.flatMap(\.steps).filter { $0.status != .passed }.map { "\($0.text): \($0.message ?? "")" })" }

  @Test(arguments: ["login", "signup"]) func passesAndReplays(_ name: String) async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let first = try await run(name)
    #expect(first.status == .passed, why(first))
    let second = try await run(name, zeroCalls: true)
    #expect(second.status == .passed, why(second))
    #expect(second.modelCalls == 0)
    #expect(second.memoryHits == second.scenarios.flatMap(\.steps).filter { !$0.actions.isEmpty }.count)
    #expect(second.memoryHits > 0)
  }

  @Test func wrongMessageFailsAsAnAssertion() async throws {
    defer { try? FileManager.default.removeItem(at: root) }
    let r = try await run("login-wrong-message")
    #expect(r.status == .failed)
    #expect(r.scenarios[0].steps.filter { $0.status == .failed }.map(\.deviation) == [.assertionFailed])
  }
}
