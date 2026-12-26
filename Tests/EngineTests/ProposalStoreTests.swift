import XCTest
import UnderstudyCore
@testable import Engine

final class ProposalStoreTests: XCTestCase {
  private let root = FileManager.default.temporaryDirectory.appendingPathComponent("proposals-\(UUID().uuidString)")

  private func proposal(_ id: String, after: String = "Sign in", at: TimeInterval = 0) -> Proposal {
    Proposal(id: id, createdAt: Date(timeIntervalSince1970: at), runId: "r1", playbookPath: "playbooks/a.feature.md", playbookId: "a",
             scenario: "S", stepIndex: 0, stepText: "I tap \"Login\"", kind: .renamed, summary: "Login is now Sign in",
             before: "Login", after: after)
  }

  func testAddListAcceptReject() throws {
    let store = ProposalStore(root: root)
    try store.add(proposal("p1", at: 1))
    try store.add(proposal("p2", after: "Log on", at: 2))
    XCTAssertEqual(store.list(state: .pending).map(\.id), ["p2", "p1"])
    XCTAssertEqual(try store.accept(id: "p1").state, .accepted)
    XCTAssertEqual(try store.reject(id: "p2").state, .rejected)
    let again = ProposalStore(root: root)
    XCTAssertEqual(again.list(state: .pending).count, 0)
    XCTAssertEqual(again.list().count, 2)
    XCTAssertNotNil(again.get(id: "p1")?.reviewedAt)
    XCTAssertThrowsError(try again.accept(id: "p1"))
    XCTAssertThrowsError(try again.reject(id: "nope"))
  }

  func testRepeatedSuggestionIsQueuedOnceAndDecisionsStay() throws {
    let store = ProposalStore(root: root)
    try store.add(proposal("p1"))
    try store.add(proposal("p2"))
    XCTAssertEqual(store.list().map(\.id), ["p1"])
    _ = try store.reject(id: "p1")
    try store.add(proposal("p1"))
    XCTAssertEqual(store.get(id: "p1")?.state, .rejected)
  }
}
