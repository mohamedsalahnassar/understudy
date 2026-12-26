import Foundation
import Testing
import UnderstudyCore
import ModelKit
@testable import Engine

private final class Counter: @unchecked Sendable {
  private let lock = NSLock(); private var n = 0
  func bump() { lock.lock(); n += 1; lock.unlock() }
  var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

@Suite struct VisionSpeedTests {
  @Test func stepsThatDescribeALookAreRecognised() {
    let t = "I press the globe symbol at the bottom"
    #expect(StepLanguage.isPointable(t))
    #expect(StepLanguage.typedText(t) == nil)
    #expect(StepLanguage.quotedTarget(t) == nil)
    #expect(StepLanguage.dependsOnLooks(t))
    #expect(!StepLanguage.dependsOnLooks("I tap the Login button"))
  }

  private let odd = "do something unusual with the page"
  private var looks: Playbook { Bench.playbook(when: ["the app is launched", odd], then: ["I should see \"Login\""]) }
  private func learnsByTree() -> StubTree { StubTree { _ in .act([PlannedAction(kind: .tap, identifier: "Login", label: "Login")]) } }

  /// Runs the playbook; the models counted are the ones started by the warm-up.
  private func warmedModels(_ b: Bench, _ p: Playbook, useMemory: Bool, record: Bool = false) async throws -> Int {
    let counter = Counter()
    b.lanes.warmUp = { counter.bump() }
    let r = try await b.run(p) { $0.useMemory = useMemory; $0.recordMemory = record }
    for _ in 0..<20 where counter.value == 0 { try await Task.sleep(nanoseconds: 50_000_000) }
    return counter.value
  }

  @Test func modelsWarmWhenMemoryIsOff() async throws {
    let b = Bench(); b.lanes.tree = learnsByTree()
    #expect(try await warmedModels(b, looks, useMemory: false) == 1)
  }

  @Test func modelsWarmWhenAStepHasNoMemory() async throws {
    let b = Bench(); b.lanes.tree = learnsByTree()
    #expect(try await warmedModels(b, looks, useMemory: true) == 1)
  }

  @Test func aReplayWithFullMemoryStartsNoModel() async throws {
    let b = Bench(); b.lanes.tree = learnsByTree()
    _ = try await warmedModels(b, looks, useMemory: true, record: true)        // learns it from the model
    #expect(b.memory.count > 0)
    #expect(b.memory.knows(scenario: "Login", keyword: .when, step: odd, platform: .ios))
    #expect(try await warmedModels(b, looks, useMemory: true) == 0)
  }

  @Test func stepsTheRulesReadNeedNoModelEvenWithoutMemory() async throws {
    let b = Bench()
    #expect(!HeuristicDecider.reads(odd))
    #expect(try await warmedModels(b, Bench.playbook(), useMemory: true) == 0)
  }
}
