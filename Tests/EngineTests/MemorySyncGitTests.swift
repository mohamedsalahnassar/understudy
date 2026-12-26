import XCTest
import UnderstudyCore
@testable import Engine

/// Git flows, on temporary repositories with local bare remotes only.
final class MemorySyncGitTests: MemorySyncCase {
  func git(_ dir: URL?, _ args: [String]) -> String {
    var full = ["-c", "user.name=Test", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main"]
    if let dir { full += ["-C", dir.path] }
    return Shell.run("git", full + args, timeout: 60).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func testTwoPeopleShareThroughABareRemote() throws {
    let bare = folder("remote.git")
    _ = git(nil, ["init", "-q", "--bare", bare.path])
    let a = folder("a"), b = folder("b")
    try learnTap(a, step: "I tap \"Go\"", label: "Go")
    let ra = try MemorySync.sync(workDir: a, repo: bare.path, scrubber: ShareScrubber(environment: [:]))
    XCTAssertTrue(ra.pushed); XCTAssertEqual(ra.commits, 1)
    XCTAssertEqual(git(bare, ["rev-parse", "--verify", "understudy-memory"]).count, 40)

    // B has never seen it, and learns something else.
    try learnTap(b, step: "I tap \"Stop\"", label: "Stop")
    let rb = try MemorySync.sync(workDir: b, repo: bare.path, scrubber: ShareScrubber(environment: [:]))
    XCTAssertEqual(rb.imported.added, 1); XCTAssertTrue(rb.pushed)
    XCTAssertEqual(memory(b).count, 2)

    // A picks up B's entry; a sync with nothing new makes no commit.
    let ra2 = try MemorySync.sync(workDir: a, repo: bare.path, scrubber: ShareScrubber(environment: [:]))
    XCTAssertEqual(ra2.imported.added, 1); XCTAssertEqual(memory(a).count, 2)
    let ra3 = try MemorySync.sync(workDir: a, repo: bare.path, scrubber: ShareScrubber(environment: [:]))
    XCTAssertEqual(ra3.commits, 0); XCTAssertEqual(ra3.imported.added, 0)
    let log = git(bare, ["log", "--format=%s", "understudy-memory"]).split(separator: "\n")
    XCTAssertEqual(log.count, 2)
    // Only the memory branch exists on the remote; one file per entry.
    XCTAssertEqual(git(bare, ["for-each-ref", "--format=%(refname:short)", "refs/heads"]), "understudy-memory")
    XCTAssertEqual(git(bare, ["ls-tree", "-r", "--name-only", "understudy-memory"]).split(separator: "\n").count, 2)
  }

  func testSyncLeavesTheRepositoryItWasPointedAtAlone() throws {
    let repo = folder("code")
    _ = git(repo, ["init", "-q", "-b", "main"])
    try "hello\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
    _ = git(repo, ["add", "a.txt"]); _ = git(repo, ["commit", "-q", "-m", "first"])
    try "dirty\n".write(to: repo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)   // uncommitted work
    let before = git(repo, ["status", "--porcelain"]) + git(repo, ["rev-parse", "HEAD"]) + git(repo, ["branch", "--show-current"])
    let work = folder("w")
    try learnTap(work)
    let r = try MemorySync.sync(workDir: work, repo: repo.path, branch: "team-memory", scrubber: ShareScrubber(environment: [:]))
    XCTAssertTrue(r.pushed)
    XCTAssertEqual(git(repo, ["status", "--porcelain"]) + git(repo, ["rev-parse", "HEAD"]) + git(repo, ["branch", "--show-current"]), before)
    XCTAssertEqual(git(repo, ["show", "team-memory:memory"]).contains("pb"), true)
    XCTAssertEqual(try String(contentsOf: repo.appendingPathComponent("a.txt"), encoding: .utf8), "dirty\n")
  }

  func testNewerEntryWinsAcrossPeopleAndATieKeepsLocal() throws {
    let bare = folder("remote.git")
    _ = git(nil, ["init", "-q", "--bare", bare.path])
    let a = folder("a"), b = folder("b")
    let scrub = ShareScrubber(environment: [:])
    try learnTap(a, label: "Mine-A")
    _ = try MemorySync.sync(workDir: a, repo: bare.path, scrubber: scrub)
    // B learned the same step differently on the same day: a tie, so each keeps their own.
    try learnTap(b, label: "Mine-B")
    _ = try MemorySync.sync(workDir: b, repo: bare.path, scrubber: scrub)
    XCTAssertEqual(memory(b).all.first?.actions?.first?.locator?.label, "Mine-B")
    // A newer entry on the remote (a later day) replaces the local one at the next sync.
    let work = folder("c")
    let probe = folder("probe")
    _ = git(nil, ["clone", "-q", "-b", "understudy-memory", bare.path, probe.path])
    let file = allFiles(probe).first { $0.hasSuffix(".json") }!
    var e = try EngineJSON.decoder().decode(SharedMemoryEntry.self, from: Data(contentsOf: probe.appendingPathComponent(file)))
    e.lastSeen = "2999-01-01"; e.actions?[0].locator?.label = "From-the-future"
    try EngineJSON.encoder(pretty: true).encode(e).write(to: probe.appendingPathComponent(file))
    _ = git(probe, ["commit", "-qam", "newer"]); _ = git(probe, ["push", "-q", "origin", "understudy-memory"])
    _ = work
    _ = try MemorySync.sync(workDir: a, repo: bare.path, scrubber: scrub)
    XCTAssertEqual(memory(a).all.first?.actions?.first?.locator?.label, "From-the-future")
  }

  func testNothingToShareIsNotAnError() throws {
    let bare = folder("remote.git")
    _ = git(nil, ["init", "-q", "--bare", bare.path])
    let r = try MemorySync.sync(workDir: folder("empty"), repo: bare.path, scrubber: ShareScrubber(environment: [:]))
    XCTAssertFalse(r.pushed); XCTAssertEqual(r.commits, 0)
    XCTAssertEqual(git(bare, ["for-each-ref", "refs/heads"]), "")
  }

  func testRejectsBadBranchNames() {
    XCTAssertThrowsError(try MemorySync.sync(workDir: folder("w"), repo: folder("r").path, branch: "-bad name"))
  }
}
