// Which deciders a run may use, plus the local-then-frontier fallback used by the `auto` policy.
import Foundation
import UnderstudyCore

public struct Lanes: Sendable {
  public var heuristic: StepDecider
  public var tree: StepDecider?
  public var vision: VisionGrounder?
  public var judge: AssertionJudge?
  public var planner: StepDecider?
  /// Answers "what changed?" about a failed step. It decides no verdict, so it needs no second signal. Nil: the judge.
  public var explainer: AssertionJudge?
  /// Gets the vision model ready. Called in the background when a run starts, so that no step pays for loading it.
  public var warmUp: (@Sendable () async throws -> Void)?
  public init(heuristic: StepDecider, tree: StepDecider? = nil, vision: VisionGrounder? = nil,
              judge: AssertionJudge? = nil, planner: StepDecider? = nil) {
    self.heuristic = heuristic; self.tree = tree; self.vision = vision; self.judge = judge; self.planner = planner
  }
  var hasModelDecider: Bool { tree != nil || planner != nil || vision != nil }
  /// "L0h=heuristic, L1=…": recorded in the result so a report says what was available.
  public var summary: String {
    [("L0h", heuristic.name), ("L1", tree?.name), ("L2", vision?.name), ("L3", judge?.name), ("L4", planner?.name)]
      .compactMap { k, v in v.map { "\(k)=\($0)" } }.joined(separator: ", ")
  }
}

/// Collects model calls that the provider protocols can't return: attempts that threw, and the losing half of a fallback.
final class UsageTrace: @unchecked Sendable {
  @TaskLocal static var current: UsageTrace?
  private let lock = NSLock()
  private var items: [ModelUsage] = []
  func add(_ u: ModelUsage) { lock.withLock { items.append(u) } }
  func drain() -> [ModelUsage] { lock.withLock { defer { items = [] }; return items } }
}

func isModelCall(_ u: ModelUsage) -> Bool { u.lane != .memory && u.lane != .heuristic }

/// A cancelled URL request can arrive before the enclosing task observes cancellation.
func checkProviderCancellation(_ error: Error) throws {
  try Task.checkCancellation()
  if error is CancellationError || (error as? URLError)?.code == .cancelled { throw CancellationError() }
}

/// Local first; the second decider is asked only when the first throws or can't resolve the step.
public struct FallbackDecider: StepDecider {
  let first: StepDecider, second: StepDecider
  public init(_ first: StepDecider, _ second: StepDecider) { self.first = first; self.second = second }
  public var name: String { "\(first.name) → \(second.name)" }
  public func decide(_ ctx: StepContext) async throws -> (StepIntent, ModelUsage) {
    try Task.checkCancellation()
    let t0 = Clock.monoMs()
    do {
      let (intent, usage) = try await first.decide(ctx)
      switch intent {
      case .unsupported: break
      case .act(let a) where a.isEmpty: break
      default: return (intent, usage)
      }
      UsageTrace.current?.add(usage)
    } catch {
      try checkProviderCancellation(error)
      UsageTrace.current?.add(ModelUsage(provider: first.name, lane: .tree, latencyMs: Clock.monoMs() - t0))
    }
    try Task.checkCancellation()
    return try await second.decide(ctx)
  }
}

public struct FallbackGrounder: VisionGrounder {
  let first: VisionGrounder, second: VisionGrounder
  public init(_ first: VisionGrounder, _ second: VisionGrounder) { self.first = first; self.second = second }
  public var name: String { "\(first.name) → \(second.name)" }
  public func ground(instruction: String, screenshot: Screenshot, screenSize: Point) async throws -> (Point?, ModelUsage) {
    try Task.checkCancellation()
    let t0 = Clock.monoMs()
    do {
      let r = try await first.ground(instruction: instruction, screenshot: screenshot, screenSize: screenSize)
      if r.0 != nil { return r }
      UsageTrace.current?.add(r.1)
    } catch {
      try checkProviderCancellation(error)
      UsageTrace.current?.add(ModelUsage(provider: first.name, lane: .vision, latencyMs: Clock.monoMs() - t0))
    }
    try Task.checkCancellation()
    return try await second.ground(instruction: instruction, screenshot: screenshot, screenSize: screenSize)
  }
  /// Only the model that pointed is asked; the other one says nil.
  public func confirms(_ usage: ModelUsage, instruction: String, screenshot: Screenshot) async throws -> (Bool, ModelUsage)? {
    if let r = try await first.confirms(usage, instruction: instruction, screenshot: screenshot) { return r }
    return try await second.confirms(usage, instruction: instruction, screenshot: screenshot)
  }
}

/// Falls back only when the first judge is broken. A "no" is an answer: we never shop around for a "yes".
public struct FallbackJudge: AssertionJudge {
  let first: AssertionJudge, second: AssertionJudge
  public init(_ first: AssertionJudge, _ second: AssertionJudge) { self.first = first; self.second = second }
  public var name: String { "\(first.name) → \(second.name)" }
  public func judge(_ assertion: Assertion, tree: UITree, screenshot: Screenshot?) async throws -> (Verdict, ModelUsage) {
    try Task.checkCancellation()
    let t0 = Clock.monoMs()
    do { return try await first.judge(assertion, tree: tree, screenshot: screenshot) } catch {
      try checkProviderCancellation(error)
      UsageTrace.current?.add(ModelUsage(provider: first.name, lane: .judge, latencyMs: Clock.monoMs() - t0))
    }
    try Task.checkCancellation()
    return try await second.judge(assertion, tree: tree, screenshot: screenshot)
  }
}
