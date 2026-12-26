import XCTest
import UnderstudyCore
@testable import Engine

final class MemorySyncReviewTests: MemorySyncCase {
  func git(_ dir: URL?, _ args: [String]) -> String {
    var full = ["-c", "user.name=Test", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"]
    if let dir { full += ["-C", dir.path] }
    return Shell.run("git", full + args, timeout: 60).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  static let playbook = """
  ---
  id: login
  ---
  # Feature: Login

  ## Scenario: Sign in

  * Given the app is launched
  * When I tap "Login"
  * Then I should see "Welcome"

  ## Scenario: Other

  * When I tap "Login"
  """

  /// A project that is also the git repository, with one playbook on `main`.
  func makeProject() throws -> (project: URL, work: URL) {
    let project = folder("project")
    _ = git(project, ["init", "-q", "-b", "main"])
    let dir = project.appendingPathComponent("playbooks")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    try Self.playbook.write(to: dir.appendingPathComponent("login.feature.md"), atomically: true, encoding: .utf8)
    _ = git(project, ["add", "."]); _ = git(project, ["commit", "-q", "-m", "playbooks"])
    return (project, project.appendingPathComponent(".understudy"))
  }

  func proposal(_ id: String, kind: ChangeKind = .renamed, edit: String?, step: String = "I tap \"Login\"", scenario: String = "Sign in", at: TimeInterval) -> Proposal {
    Proposal(id: id, createdAt: Date(timeIntervalSince1970: at), runId: "run-\(id)", playbookPath: "playbooks/login.feature.md", playbookId: "login",
             scenario: scenario, stepIndex: 1, stepText: step, kind: kind, summary: "Summary of \(id)", before: "tap Login", after: "tap Sign in",
             playbookEdit: edit, evidence: ["screens/step-1.png"])
  }

  func testAcceptedProposalsBecomeOneCommitEachOnANewBranch() throws {
    let (project, work) = try makeProject()
    let store = ProposalStore(root: work)
    try store.add(proposal("p1", edit: "change this step to: When I tap \"Sign in\"", at: 1))
    try store.add(proposal("p2", kind: .insertedStep, edit: "add before this step: When I tap \"Accept\"", step: "I should see \"Welcome\"", at: 2))
    try store.add(proposal("p3", kind: .removedStep, edit: "remove this step, or the steps up to the screen that comes now", at: 3))
    try store.add(proposal("p4", kind: .branch, edit: nil, step: "I tap \"Other\"", at: 4))
    try store.add(proposal("p5", edit: "change this step to: I tap \"Never\"", step: "I tap \"Pending\"", at: 5))
    for id in ["p1", "p2", "p3", "p4"] { _ = try store.accept(id: id) }

    let headBefore = git(project, ["rev-parse", "HEAD"])
    let r = try ReviewExport.run(project: project, workDir: work, options: ReviewExportOptions(repo: project, branch: "understudy/changes"))
    XCTAssertEqual(r.commits.map(\.id), ["p1", "p2"])
    XCTAssertEqual(r.notExported.map(\.id).sorted(), ["p3", "p4"])
    // The checkout you work in stays where it is.
    XCTAssertEqual(git(project, ["branch", "--show-current"]), "main")
    XCTAssertEqual(git(project, ["rev-parse", "HEAD"]), headBefore)
    XCTAssertEqual(git(project, ["status", "--porcelain"]).replacingOccurrences(of: ".understudy/\n", with: ""), "?? .understudy/")
    XCTAssertEqual(git(project, ["worktree", "list"]).split(separator: "\n").count, 1)

    XCTAssertEqual(git(project, ["rev-list", "--count", "main..understudy/changes"]), "2")
    let text = git(project, ["show", "understudy/changes:playbooks/login.feature.md"])
    XCTAssertTrue(text.contains("* Given the app is launched\n* When I tap \"Sign in\"\n* When I tap \"Accept\"\n* Then I should see \"Welcome\""))
    XCTAssertTrue(text.contains("## Scenario: Other\n\n* When I tap \"Login\""), "other scenario's identical step is untouched")
    let msg = git(project, ["log", "--format=%B", "main..understudy/changes"])
    for needle in ["run-p1", "Proposal p1", "tap Login", "tap Sign in", ".understudy/runs/run-p1/screens/step-1.png"] { XCTAssertTrue(msg.contains(needle), needle) }

    let body = try String(contentsOf: r.bodyPath!, encoding: .utf8)
    XCTAssertTrue(body.contains("## Summary")); XCTAssertTrue(body.contains("## Needs a manual edit"))
    XCTAssertTrue(body.contains("Before: tap Login")); XCTAssertTrue(body.contains("After: tap Sign in"))
    XCTAssertTrue(body.contains(".understudy/runs/run-p1/screens/step-1.png"))
    XCTAssertTrue(body.contains("remove this step, or the steps up to"))
    XCTAssertFalse(body.contains("Never"))

    // Taken items are not exported twice, and a branch name is never reused.
    XCTAssertThrowsError(try ReviewExport.run(project: project, workDir: work, options: ReviewExportOptions(repo: project, branch: "understudy/changes")))
    let again = try ReviewExport.run(project: project, workDir: work, options: ReviewExportOptions(repo: project, branch: "second"))
    XCTAssertTrue(again.nothingToExport)
    XCTAssertEqual(git(project, ["branch", "--list", "second"]), "")
  }

  func testOnlyApprovedCasesThatPassedAreExported() throws {
    let (project, work) = try makeProject()
    let store = try CaseStore.create(project: project, app: "com.example", platform: .ios, device: nil)
    func add(_ title: String, _ decision: ExploredCase.Decision, passed: Bool?) throws {
      let path = "playbooks/explored/\(title).feature.md"
      var c = ExploredCase(id: "", title: title, area: "Login", kind: "main", priority: 1, why: "w", expected: "e", steps: ["I should see \"Welcome\""], walked: true,
                           pictures: [], doubts: [], weak: [], interruptions: "", decision: decision)
      if let passed {
        c.result = .init(passed: passed, message: "replayed", weak: [], playbook: path, runDir: "", picture: nil, at: Date())
        try FileManager.default.createDirectory(at: project.appendingPathComponent("playbooks/explored"), withIntermediateDirectories: true)
        try Self.playbook.write(to: project.appendingPathComponent(path), atomically: true, encoding: .utf8)
      }
      try store.change { $0.cases.append(c); $0.cases[$0.cases.count - 1].id = "C\($0.cases.count)" }
    }
    try add("good", .approved, passed: true); try add("fails", .approved, passed: false)
    try add("unwritten", .approved, passed: nil); try add("refused", .rejected, passed: true)
    let options = { ReviewExportOptions(repo: project, branch: $0) }
    XCTAssertTrue(try ReviewExport.run(project: project, workDir: work, options: options("early")).nothingToExport, "the review is not done")
    try store.change { $0.reviewedAt = Date() }
    let r = try ReviewExport.run(project: project, workDir: work, options: options("cases"))
    XCTAssertEqual(r.commits.map(\.subject), ["good"])
    XCTAssertEqual(git(project, ["show", "--name-only", "--format=", "cases"]), "playbooks/explored/good.feature.md")
    XCTAssertTrue(try ReviewExport.run(project: project, workDir: work, options: options("again")).nothingToExport, "taken once")
  }

  func testOpenPRPushesAndCallsGhDraftWithAFakeGh() throws {
    let (project, work) = try makeProject()
    let bare = folder("origin.git")
    _ = git(nil, ["init", "-q", "--bare", bare.path])
    _ = git(project, ["remote", "add", "origin", bare.path])
    let store = ProposalStore(root: work)
    try store.add(proposal("p1", edit: "change this step to: When I tap \"Sign in\"", at: 1))
    _ = try store.accept(id: "p1")
    let log = scratch.appendingPathComponent("gh.log")
    let gh = scratch.appendingPathComponent("gh")
    try "#!/bin/sh\npwd >> '\(log.path)'\nfor a in \"$@\"; do echo \"arg:$a\" >> '\(log.path)'; done\ncat \"$(echo \"$@\" | sed -n 's/.*--body-file \\([^ ]*\\).*/\\1/p')\" >> '\(log.path)'\necho https://example.invalid/pr/1\n"
      .write(to: gh, atomically: true, encoding: .utf8)
    _ = Shell.run("/bin/chmod", ["+x", gh.path])

    let r = try ReviewExport.run(project: project, workDir: work, options: ReviewExportOptions(repo: project, branch: "fix", openPR: true, gh: gh.path))
    XCTAssertTrue(r.pushed); XCTAssertEqual(r.prURL, "https://example.invalid/pr/1")
    XCTAssertEqual(git(bare, ["rev-list", "--count", "fix"]), git(project, ["rev-list", "--count", "fix"]))
    let called = try String(contentsOf: log, encoding: .utf8)
    for needle in ["arg:pr", "arg:create", "arg:--draft", "arg:--head", "arg:fix", "arg:--body-file", "Needs a manual edit".isEmpty ? "" : "## Summary"] { XCTAssertTrue(called.contains(needle), needle) }
    XCTAssertTrue(called.hasPrefix(project.resolvingSymlinksInPath().path), "gh runs inside the repository")
  }

  func testNoPRWithoutTheFlag() throws {
    let (project, work) = try makeProject()
    let store = ProposalStore(root: work)
    try store.add(proposal("p1", edit: "change this step to: When I tap \"Sign in\"", at: 1))
    _ = try store.accept(id: "p1")
    let r = try ReviewExport.run(project: project, workDir: work, options: ReviewExportOptions(repo: project, branch: "fix", gh: "/nonexistent/gh"))
    XCTAssertFalse(r.pushed); XCTAssertNil(r.prURL)
  }

  func testEditsMustBeMechanicalAndUnambiguous() {
    func p(_ edit: String, step: String = "I tap \"Login\"") -> Proposal {
      Proposal(id: "x", createdAt: Date(), runId: "r", playbookPath: "a", playbookId: "a", scenario: "Sign in", stepIndex: 0, stepText: step, kind: .renamed, summary: "s", playbookEdit: edit)
    }
    func manual(_ r: PlaybookEdit.Result) -> Bool { if case .manual = r { return true } else { return false } }
    XCTAssertTrue(manual(PlaybookEdit.apply(p("add to the front-matter: requires: [<what the sign-in playbook provides>]"), to: Self.playbook)))
    XCTAssertTrue(manual(PlaybookEdit.apply(p("change this step to: I tap \"X\"", step: "I tap \"Missing\""), to: Self.playbook)))
    // Two identical steps in the scope: not guessed.
    XCTAssertTrue(manual(PlaybookEdit.apply(p("remove this step"), to: Self.playbook.replacingOccurrences(of: "* Given the app is launched", with: "* When I tap \"Login\""))))
    if case .edited(let t) = PlaybookEdit.apply(p("remove this step"), to: Self.playbook) { XCTAssertFalse(t.components(separatedBy: "## Scenario: Other")[0].contains("I tap \"Login\"")) } else { XCTFail() }
    if case .edited(let t) = PlaybookEdit.apply(p("change this step to: I tap \"Sign in\""), to: Self.playbook) { XCTAssertTrue(t.contains("* When I tap \"Sign in\"")) } else { XCTFail() }
  }
}
