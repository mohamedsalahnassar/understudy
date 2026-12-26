// The run API shared by the CLI and the MCP server.
import Foundation

public enum ModelPolicy: String, Codable, Sendable, CaseIterable {
  case offline      // heuristic + memory only; fails a step rather than call any model
  case local        // + local MLX sidecar (Qwen3-VL-2B tree, MAI-UI-2B vision) / Apple FM
  case frontier     // + Codex CLI (ChatGPT sign-in) for tree/vision/judge
  case auto         // local first, frontier as fallback
}

public struct RunRequest: Codable, Sendable {
  public var playbookPath: String
  public var deviceId: String?          // nil = first booted device of the playbook's platform
  public var platform: Platform?
  public var policy: ModelPolicy
  public var useMemory: Bool            // read decision memory
  public var recordMemory: Bool         // write decision memory after a passing step
  public var outputRoot: String         // usually <project>/.understudy/runs
  public var memoryRoot: String         // usually <project>/.understudy/memory
  public var scenarioFilter: String?    // substring of scenario name
  public var tagFilter: [String]
  public var data: [String: String]     // overrides front-matter `data`
  public var expectZeroModelCalls: Bool // fail the run if any model is called (replay proof)
  public var captureEvidence: Bool
  public var allowSensitiveScreenshots: Bool? // nil and false both withhold sensitive images from models
  public var strict: Bool?              // true refuses playbooks that are unfinished import drafts; nil and false only warn
  public var toolsPath: String?         // `.suite/tools.yaml` to use (nil: found by walking up from the playbook)
  public var toolEnvironment: String?   // Environment profile (nil: the playbook's `env:`, else the first profile)
  public var approvedTools: [String]?   // Tools listed under `confirm:` that this run may call (`--approve`)
  public var assumedPredicates: [String]? // Facts declared already true for this run (`--assume`); the planner records them as cached and does not probe or satisfy them
  public var omitLastAction: Bool?      // true leaves out each scenario's last action before its checks: a test worth having fails then (`prove`)
  public init(playbookPath: String, deviceId: String? = nil, platform: Platform? = nil, policy: ModelPolicy = .local,
              useMemory: Bool = true, recordMemory: Bool = true, outputRoot: String, memoryRoot: String,
              scenarioFilter: String? = nil, tagFilter: [String] = [], data: [String: String] = [:],
              expectZeroModelCalls: Bool = false, captureEvidence: Bool = true) {
    self.playbookPath = playbookPath; self.deviceId = deviceId; self.platform = platform; self.policy = policy
    self.useMemory = useMemory; self.recordMemory = recordMemory; self.outputRoot = outputRoot; self.memoryRoot = memoryRoot
    self.scenarioFilter = scenarioFilter; self.tagFilter = tagFilter; self.data = data
    self.expectZeroModelCalls = expectZeroModelCalls; self.captureEvidence = captureEvidence
  }
}

/// Streamed while a run executes. Written as JSON lines to <runDir>/events.jsonl so other programs can follow it.
public enum RunEvent: Codable, Sendable {
  case runStarted(runId: String, runDir: String, device: DeviceInfo)
  case plan(RunPlan)                    // How the run's `requires` will be (then were) satisfied
  case scenarioStarted(name: String)
  case stepStarted(index: Int, text: String)
  case stepFinished(StepResult)
  case scenarioFinished(name: String, status: Status)
  case log(level: String, message: String)
  case runFinished(runDir: String, status: Status)
}

public protocol RunEventSink: Sendable {
  func emit(_ event: RunEvent)
}
