import Foundation
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct CancellationTests {
  @Test func localCancellationNeverStartsFrontier() async throws {
    for error: Error in [CancellationError(), URLError(.cancelled)] {
      let b = Bench()
      let frontier = StubTree { _ in .unsupported(reason: "unexpected") }
      let local = StubTree { _ in throw error }
      b.lanes.tree = FallbackDecider(local, frontier)
      b.lanes.planner = frontier
      _ = try await b.run(Bench.playbook(when: ["go to the login screen"]))
      #expect(local.seen.count == 1)
      #expect(frontier.seen.isEmpty)
    }
  }
}
