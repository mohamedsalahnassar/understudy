import Foundation
import UnderstudyCore

/// Sample data for tests and for design/samples/report-sample. Not a real run.
enum Fixtures {
  static let device = DeviceInfo(id: "00000000-SAMPLE", name: "iPhone 17", platform: .ios, osVersion: "27.3", state: "booted")

  static func step(_ index: Int, _ keyword: String, _ text: String, lane: Lane?, ms: Double, settle: Double? = nil,
                   by: String? = nil, status: Status = .passed, shot: Int? = nil, models: [ModelUsage] = [],
                   deviation: DeviationKind = .none, message: String? = nil) -> StepResult {
    StepResult(index: index, keyword: keyword, text: text, line: 10 + index, status: status, lane: lane,
               resolvedBy: by, models: models, deviation: deviation, message: message, durationMs: ms, settleMs: settle,
               screenshotPath: shot.map { String(format: "steps/%03d.png", $0) })
  }

  static let treeCall = ModelUsage(provider: "mlx:Qwen3-VL-2B-Instruct-4bit", lane: .tree, latencyMs: 418)
  static let visionCall = ModelUsage(provider: "mlx:MAI-UI-2B-4bit", lane: .vision, latencyMs: 1213)
  static let judgeCall = ModelUsage(provider: "mlx:Qwen3-VL-2B-Instruct-4bit", lane: .judge, latencyMs: 640)

  static var passedScenario: ScenarioResult {
    ScenarioResult(name: "Successful login", tags: ["smoke", "login"], status: .passed, steps: [
      step(1, "Given", "I am on the login tab", lane: .heuristic, ms: 812, settle: 604, by: "heuristic: id=Login", shot: 1),
      step(2, "When", "I enter \"bob@example.com\" into the \"Email\" field", lane: .heuristic, ms: 388, settle: 251,
           by: "heuristic: id=input-email", shot: 2),
      step(3, "And", "I enter \"••••\" into the \"Password\" field", lane: .memory, ms: 301, settle: 250,
           by: "memory: id=input-password", shot: 3),
      step(4, "And", "I submit the form", lane: .tree, ms: 934, settle: 596, by: "mlx tree: @e14", shot: 4, models: [treeCall]),
      step(5, "Then", "I should see a Success alert", lane: .judge, ms: 702, by: "mlx judge", shot: 5, models: [judgeCall]),
      step(6, "And", "the alert should be closed when I click on OK", lane: .vision, ms: 1684, settle: 612,
           by: "mlx vision: (196, 455)", shot: 6, models: [visionCall]),
    ], durationMs: 5102)
  }

  static var failedScenario: ScenarioResult {
    ScenarioResult(name: "Login shows a welcome message", tags: ["login"], status: .failed, steps: [
      step(1, "Given", "I am on the login tab", lane: .memory, ms: 246, settle: 250, by: "memory: id=Login", shot: 7),
      step(2, "When", "I enter \"bob@example.com\" into the \"Email\" field", lane: .memory, ms: 219, settle: 250,
           by: "memory: id=input-email", shot: 8),
      step(3, "And", "I tap \"LOGIN\"", lane: .heuristic, ms: 455, settle: 590, by: "heuristic: id=button-LOGIN", shot: 9),
      step(4, "Then", "I should see \"Welcome back, Bob\"", lane: .judge, ms: 3180, by: "tree check + mlx judge",
           status: .failed, shot: 10, models: [judgeCall], deviation: .assertionFailed,
           message: "Expected text \"Welcome back, Bob\". The screen shows an alert titled \"Success\" with \"You are logged in!\"."),
      step(5, "And", "I tap \"OK\"", lane: nil, ms: 0, status: .skipped),
    ], durationMs: 4100)
  }

  static func run(_ scenarios: [ScenarioResult], status: Status, environment: [String: String] = [:]) -> RunResult {
    let calls = scenarios.flatMap(\.steps).flatMap(\.models).count
    let hits = scenarios.flatMap(\.steps).filter { $0.lane == .memory }.count
    return RunResult(runId: "sample-20261220-090000-login", tool: "\(Brand.productName) \(Brand.version)",
                     playbookPath: "playbooks/sample/login.feature.md", playbookId: "sample-login",
                     featureName: "Login (sample data)", device: device, modelPolicy: "local",
                     startedAt: Date(timeIntervalSince1970: 1_797_757_200), durationMs: 9460, status: status,
                     scenarios: scenarios, modelCalls: calls, memoryHits: hits, environment: environment)
  }

  static var passed: RunResult { run([passedScenario], status: .passed) }
  static var failed: RunResult {
    run([passedScenario, failedScenario], status: .failed,
        environment: ["xcode": "27.3", "appVersion": "2.2.0", "OPENAI_API_TOKEN": "tok-must-not-appear",
                      "MySecretThing": "secret-must-not-appear", "db_Password": "password-must-not-appear"])
  }
}
