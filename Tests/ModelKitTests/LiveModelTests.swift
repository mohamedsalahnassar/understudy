// Against the real sidecar and models. Skipped unless <PREFIX>_LIVE_MODELS=1 (Codex: <PREFIX>_LIVE_CODEX=1).
import Foundation
import Testing
import UnderstudyCore
@testable import ModelKit

private let env = ProcessInfo.processInfo.environment
private func flag(_ name: String) -> Bool { env[ModelEnv.name(name)] == "1" }

private func context(_ text: String) -> StepContext {
  StepContext(step: PlaybookStep(keyword: .when, effectiveKeyword: .when, text: text, line: 1), scenario: "live",
              meta: PlaybookMeta(id: "live"), tree: loginScreen)
}

@Suite(.serialized, .enabled(if: flag("LIVE_MODELS"))) struct LiveSidecarTests {
  @Test func treeLane() async throws {
    let sidecar = MLXSidecar.shared
    try await sidecar.ensureRunning()
    defer { sidecar.stop() }
    #expect(await sidecar.health()?.ok == true)

    let (intent1, u1) = try await sidecar.treeDecider.decide(context("I submit the form"))
    print("live tree:", intent1, Int(u1.latencyMs), "ms")
    #expect(intent1 == .act([PlannedAction(kind: .tap, ref: "e9", identifier: "button-LOGIN", label: "LOGIN")]))
    let (intent2, u2) = try await sidecar.treeDecider.decide(context(#"I write "qa@example.com" as my email"#))
    print("live type:", intent2, Int(u2.latencyMs), "ms")
    if case let .act(a) = intent2 {
      #expect(a.first?.kind == .type && a.first?.ref == "e7" && a.first?.text == "qa@example.com")
    } else { Issue.record("\(intent2)") }
  }
}

@Suite(.enabled(if: flag("LIVE_CODEX"))) struct LiveCodexTests {
  /// One call only (it spends the user's ChatGPT allowance). The tree lane, because its multi-action output schema
  /// is the most demanding answer the provider asks for.
  @Test func oneTreeCall() async throws {
    let ctx = StepContext(step: PlaybookStep(keyword: .when, effectiveKeyword: .when, text: "I log in with the test account", line: 1),
                          scenario: "live", meta: PlaybookMeta(id: "live", data: ["email": "qa@example.com", "password": "Passw0rd!1"]),
                          tree: loginScreen)
    let (intent, usage) = try await CodexCLIProvider.shared.treeDecider.decide(ctx)
    print("live codex:", intent, usage)
    guard case let .act(actions) = intent else { Issue.record("expected actions, got \(intent)"); return }
    #expect(actions.map(\.kind) == [.type, .type, .tap])
    #expect(actions.map(\.ref) == ["e7", "e8", "e9"])
  }
}
