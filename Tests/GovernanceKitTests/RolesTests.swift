import Testing
import Foundation
import UnderstudyCore
@testable import GovernanceKit

private func project(_ yaml: String?) throws -> URL {
  let d = FileManager.default.temporaryDirectory.appendingPathComponent("roles-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: d.appendingPathComponent(".suite"), withIntermediateDirectories: true)
  if let y = yaml { try y.write(to: d.appendingPathComponent(".suite/roles.yaml"), atomically: true, encoding: .utf8) }
  return d
}
private let file = """
twoPersonForAssertions: true
assignments:
  - identity: alice@example.com
    roles: [reviewer]
  - identity: bob@example.com
    roles: [reviewer, runner]
  - identity: carol@example.com
    roles: [auditor]
  - identity: root@example.com
    roles: [admin]
  - identity: dave@example.com
    roles: [author]
"""
private func denied(_ body: () throws -> Void) -> String? {
  do { try body(); return nil } catch let e as UnderstudyError { return e.code + ": " + e.message } catch { return "\(error)" }
}

@Test func noRolesFileMeansEveryoneCanDoEverything() throws {
  let p = try project(nil)
  for perm in [Permission.reviewChanges, .startRun, .readOnly, .editPolicy] { try Roles.require(perm, project: p, identity: "anyone") }
  guard case .unrestricted = try ReviewGate.approve(project: p, author: nil, existing: nil, changesAssertion: true, identity: "anyone") else { Issue.record("expected unrestricted"); return }
}

@Test func rolesGatePermissionsAndNameTheMissingRole() throws {
  let p = try project(file)
  try Roles.require(.reviewChanges, project: p, identity: "alice@example.com")
  try Roles.require(.reviewChanges, project: p, identity: "ALICE@example.com")           // case-insensitive
  try Roles.require(.startRun, project: p, identity: "bob@example.com")
  try Roles.require(.readOnly, project: p, identity: "carol@example.com")
  try Roles.require(.editPolicy, project: p, identity: "root@example.com")
  try Roles.require(.startRun, project: p, identity: "root@example.com")
  let a = denied { try Roles.require(.reviewChanges, project: p, identity: "carol@example.com") }
  #expect(a?.hasPrefix("rbac.denied") == true && a?.contains("reviewer or admin") == true && a?.contains("auditor") == true && a?.contains("self-asserted") == true)
  #expect(denied { try Roles.require(.startRun, project: p, identity: "alice@example.com") }?.contains("runner or admin") == true)
  #expect(denied { try Roles.require(.editPolicy, project: p, identity: "bob@example.com") }?.contains("admin") == true)
  #expect(denied { try Roles.require(.readOnly, project: p, identity: "stranger@example.com") }?.contains("any role") == true)
  #expect(denied { try Roles.require(.reviewChanges, project: p, identity: "dave@example.com") } != nil)
}

@Test func unreadableRolesFileFailsClosed() throws {
  let p = try project("assignments: [this is: not valid")
  #expect(denied { try Roles.require(.readOnly, project: p, identity: "x") }?.hasPrefix("rbac.file") == true)
}

@Test func twoPersonNeedsTwoDistinctReviewersAndNotTheAuthor() throws {
  let p = try project(file)
  // author cannot approve their own change
  #expect(denied { _ = try ReviewGate.approve(project: p, author: "alice@example.com", existing: nil, changesAssertion: true, identity: "alice@example.com") }?.hasPrefix("rbac.author") == true)
  // first approval stays pending
  guard case .pending(let one, let need) = try ReviewGate.approve(project: p, author: "dave@example.com", existing: nil, changesAssertion: true, identity: "alice@example.com") else { Issue.record("expected pending"); return }
  #expect(one.count == 1 && need == 2 && ReviewGate.progress(one)?.hasPrefix("1 of 2 approvals") == true)
  // the same person twice is refused
  #expect(denied { _ = try ReviewGate.approve(project: p, author: "dave@example.com", existing: one, changesAssertion: true, identity: "Alice@example.com") }?.hasPrefix("rbac.duplicate") == true)
  // a second reviewer completes it
  guard case .approved(let two) = try ReviewGate.approve(project: p, author: "dave@example.com", existing: one, changesAssertion: true, identity: "bob@example.com") else { Issue.record("expected approved"); return }
  #expect(two.map(\.identity) == ["alice@example.com", "bob@example.com"])
  // a non-reviewer can't be the second
  #expect(denied { _ = try ReviewGate.approve(project: p, author: nil, existing: one, changesAssertion: true, identity: "carol@example.com") }?.hasPrefix("rbac.denied") == true)
}

@Test func changesThatDoNotTouchAssertionsNeedOneReviewer() throws {
  let p = try project(file)
  guard case .approved(let a) = try ReviewGate.approve(project: p, author: "dave@example.com", existing: nil, changesAssertion: false, identity: "alice@example.com") else { Issue.record("expected approved"); return }
  #expect(a.count == 1)
}

@Test func orgPolicyCanRequireTwoPersonWithoutARolesFile() throws {
  let p = try project(nil)
  guard case .pending = try ReviewGate.approve(project: p, author: nil, existing: nil, changesAssertion: true, identity: "anyone@x", orgRequiresTwoPerson: true) else { Issue.record("expected pending"); return }
}

@Test func assertionDetection() {
  #expect(AssertionChange.isAssertionLine("Then I see the home screen"))
  #expect(AssertionChange.isAssertionLine("  - then the total is 5"))
  #expect(AssertionChange.isAssertionLine("And [order-status] shows shipped"))
  #expect(AssertionChange.isAssertionLine("assertions:"))
  #expect(!AssertionChange.isAssertionLine("When I tap Login"))
  #expect(!AssertionChange.isAssertionLine("Given the app is open"))
  #expect(AssertionChange.affects(playbookText: "Feature: x\n  Scenario: y\n    Given a\n    Then b\n"))
  #expect(!AssertionChange.affects(playbookText: "Feature: x\n  Scenario: y\n    Given a\n    When b\n"))
}
