import XCTest
import UnderstudyCore
@testable import Engine

/// Roles and two-person review at the stores every caller (CLI, MCP) goes through.
final class RolesApprovalTests: XCTestCase {
  private var project: URL!
  override func setUpWithError() throws {
    project = FileManager.default.temporaryDirectory.appendingPathComponent("roles-store-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: project.appendingPathComponent(".suite"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: project.appendingPathComponent("playbooks"), withIntermediateDirectories: true)
    try """
    ---
    id: a
    app:
      ios: org.example.app
    platforms: [ios]
    ---
    # Feature: A

    ## Scenario: S

    * Given the app is launched
    * When I tap "Login"
    * Then I see "Home"
    * And I see "Welcome"
    * But I do not see "Error"
    * When I tap "Logout"
    * And I tap "Confirm"
    """.write(to: project.appendingPathComponent("playbooks/a.feature.md"), atomically: true, encoding: .utf8)
  }
  func testExploredCasesNeedTheSameTwoPeople() throws {
    try roles()
    let store = try CaseStore.create(project: project, app: "com.example", platform: .ios, device: nil)
    try store.change { $0.author = "author@example.com" }
    _ = try store.apply(.init(title: "Add a note", expected: "It is listed", steps: ["I should see \"Note\""]))
    XCTAssertThrowsError(try store.finishReview(identity: "author@example.com"))
    XCTAssertNotNil(try store.finishReview(identity: "alice@example.com"))
    XCTAssertNil(try store.load().reviewedAt)
    XCTAssertThrowsError(try store.finishReview(identity: "alice@example.com"))
    // A change makes the first approval void: it was for something else.
    _ = try store.apply(.init(id: "C1", expected: "It is listed first"))
    XCTAssertNotNil(try store.finishReview(identity: "bob@example.com"))
    XCTAssertNil(try store.finishReview(identity: "alice@example.com"))
    XCTAssertNotNil(try store.load().reviewedAt)
  }

  private func roles(twoPerson: Bool = true) throws {
    try """
    twoPersonForAssertions: \(twoPerson)
    assignments:
      - identity: author@example.com
        roles: [author, runner]
      - identity: alice@example.com
        roles: [reviewer]
      - identity: bob@example.com
        roles: [reviewer]
      - identity: audit@example.com
        roles: [auditor]
    """.write(to: project.appendingPathComponent(".suite/roles.yaml"), atomically: true, encoding: .utf8)
  }
  private func proposal(_ id: String, step: String, author: String? = nil, index: Int = 0, path: String = "playbooks/a.feature.md") -> Proposal {
    var p = Proposal(id: id, createdAt: Date(timeIntervalSince1970: 1), runId: "r", playbookPath: path, playbookId: "a",
                     scenario: "S", stepIndex: index, stepText: step, kind: .renamed, summary: "changed", before: "Login", after: "Sign in")
    p.author = author
    return p
  }
  private var store: ProposalStore { ProposalStore(root: project.appendingPathComponent(".understudy")) }

  func testNoRolesFileKeepsTodaysBehaviourAndStoresNothingExtra() throws {
    try store.add(proposal("p1", step: "Then I see \"Home\""))
    let p = try store.accept(id: "p1", identity: "nobody@example.com")
    XCTAssertEqual(p.state, .accepted)
    XCTAssertNil(p.approvals); XCTAssertNil(p.author)
    let json = try String(contentsOf: project.appendingPathComponent(".understudy/proposals/p1.json"), encoding: .utf8)
    XCTAssertFalse(json.contains("approvals")); XCTAssertFalse(json.contains("author"))
  }

  func testOnlyReviewersAcceptOrReject() throws {
    try roles()
    try store.add(proposal("p1", step: "I tap \"Login\""))
    for who in ["author@example.com", "audit@example.com", "stranger@example.com"] {
      XCTAssertThrowsError(try store.accept(id: "p1", identity: who)) { XCTAssertEqual(($0 as? UnderstudyError)?.code, "rbac.denied") }
      XCTAssertThrowsError(try store.reject(id: "p1", identity: who))
    }
    XCTAssertEqual(store.get(id: "p1")?.state, .pending)
    XCTAssertEqual(try store.accept(id: "p1", identity: "alice@example.com").state, .accepted)   // not an assertion: one reviewer
  }

  func testAssertionChangeNeedsTwoDistinctReviewersAndNotTheAuthor() throws {
    try roles()
    try store.add(proposal("p1", step: "Then I see \"Home\"", author: "alice@example.com"))
    // the author can't be one of the two
    XCTAssertThrowsError(try store.accept(id: "p1", identity: "alice@example.com")) { XCTAssertEqual(($0 as? UnderstudyError)?.code, "rbac.author") }
    let first = try store.accept(id: "p1", identity: "bob@example.com")
    XCTAssertEqual(first.state, .pending)
    XCTAssertEqual(first.approvalProgress?.hasPrefix("1 of 2 approvals"), true)
    // the same person twice
    XCTAssertThrowsError(try store.accept(id: "p1", identity: "BOB@example.com")) { XCTAssertEqual(($0 as? UnderstudyError)?.code, "rbac.duplicate") }
    XCTAssertEqual(store.get(id: "p1")?.approvals?.count, 1)
    // an author who is not a reviewer is refused by role first
    XCTAssertThrowsError(try store.accept(id: "p1", identity: "author@example.com")) { XCTAssertEqual(($0 as? UnderstudyError)?.code, "rbac.denied") }
  }

  /// The stored step text has no keyword; And/But follow the step before them, read from the playbook.
  func testAndAndButAfterAThenAreAssertionsButAfterAWhenAreNot() throws {
    try roles()
    let cases: [(Int, String, Bool)] = [(1, "I tap \"Login\"", false), (2, "I see \"Home\"", true), (3, "I see \"Welcome\"", true),
                                        (4, "I do not see \"Error\"", true), (6, "I tap \"Confirm\"", false),
                                        (3, "And I see \"Welcome\"", true), (6, "And I tap \"Confirm\"", false)]
    for (i, c) in cases.enumerated() {
      let p = proposal("c\(i)", step: c.1, index: c.0)
      XCTAssertEqual(AssertionResolver.affects(p, project: project), c.2, "\(c.1) at \(c.0)")
    }
    try store.add(proposal("b1", step: "I see \"Welcome\"", author: "author@example.com", index: 3))
    XCTAssertEqual(try store.accept(id: "b1", identity: "alice@example.com").state, .pending)   // needs two
  }

  func testAStepThatCannotBeFoundInThePlaybookFailsClosed() throws {
    try roles()
    XCTAssertTrue(AssertionResolver.affects(proposal("m1", step: "And I tap \"x\"", path: "playbooks/missing.feature.md"), project: project))
    XCTAssertTrue(AssertionResolver.affects(proposal("m2", step: "I tap \"nothing like it\"", index: 1), project: project))
    var other = proposal("m3", step: "I tap \"Login\"", index: 1); other.scenario = "No such scenario"
    XCTAssertTrue(AssertionResolver.affects(other, project: project))
  }

  func testSecondDistinctReviewerAccepts() throws {
    try roles()
    try store.add(proposal("p1", step: "Then I see \"Home\"", author: "author@example.com"))
    XCTAssertEqual(try store.accept(id: "p1", identity: "alice@example.com").state, .pending)
    let done = try store.accept(id: "p1", identity: "bob@example.com")
    XCTAssertEqual(done.state, .accepted)
    XCTAssertEqual(done.approvals?.map(\.identity), ["alice@example.com", "bob@example.com"])
  }

  func testAuthorIsRecordedFromTheIdentityWhenARolesFileExists() throws {
    try roles()
    setenv("UNDERSTUDY_IDENTITY", "author@example.com", 1); defer { unsetenv("UNDERSTUDY_IDENTITY") }
    try store.add(proposal("p1", step: "I tap \"Login\""))
    XCTAssertEqual(store.get(id: "p1")?.author, "author@example.com")
  }

}
