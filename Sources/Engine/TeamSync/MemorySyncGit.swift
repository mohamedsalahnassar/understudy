// `memory sync`: export, commit to a dedicated branch of a git repo, pull-rebase, import.
// Works in a private clone under `<work dir>/team-sync/`, so the repo you point at (and this checkout) is never switched,
// reset or rebased; only the dedicated branch is pushed.
import CryptoKit
import Foundation
import GovernanceKit
import UnderstudyCore

extension MemorySync {
  public struct SyncReport: Sendable {
    public var export = ExportReport()
    public var imported = ImportReport()
    public var branch = ""
    public var commits = 0                 // commits made by this sync
    public var pushed = false
    public var clone = ""                  // the private clone it worked in
  }

  /// `repo`: a path or a remote URL. The branch is created (without history shared with the code) if the repo has none.
  public static func sync(workDir: URL, repo: String, branch: String = "understudy-memory",
                          scrubber: ShareScrubber = ShareScrubber()) throws -> SyncReport {
    guard Git(dir: nil).succeeds(["check-ref-format", "--branch", branch]), !branch.hasPrefix("-") else {
      throw UnderstudyError("sync.branch", "\"\(branch)\" is not a usable branch name")
    }
    let fm = FileManager.default
    var source = repo
    if !repo.contains("://"), !repo.hasPrefix("git@") {
      source = URL(fileURLWithPath: (repo as NSString).expandingTildeInPath).standardizedFileURL.path
    }
    try Egress.require(.git, source, component: "Engine.MemorySync")     // org policy lock: non-local remotes need allowRemoteSync
    let id = SHA256.hash(data: Data(source.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    let clone = workDir.appendingPathComponent("team-sync").appendingPathComponent(id)
    let g = Git(dir: clone)
    var report = SyncReport()
    report.branch = branch; report.clone = clone.path

    if !fm.fileExists(atPath: clone.appendingPathComponent(".git").path) {
      try fm.createDirectory(at: clone.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Git(dir: nil).run(["clone", "-q", "--no-checkout", source, clone.path])
    } else {
      try g.run(["remote", "set-url", "origin", source])
      try g.run(["fetch", "-q", "--prune", "origin"])
    }

    func remoteHas() -> Bool { g.succeeds(["rev-parse", "--verify", "-q", "refs/remotes/origin/\(branch)"]) }
    if remoteHas() {
      try g.run(["checkout", "-q", "-f", "-B", branch, "origin/\(branch)"])
    } else if g.succeeds(["rev-parse", "--verify", "-q", "refs/heads/\(branch)"]) {
      try g.run(["checkout", "-q", "-f", branch])
    } else {
      // A branch of its own: no files, no history from the code.
      try g.run(["symbolic-ref", "HEAD", "refs/heads/\(branch)"])
      try g.run(["rm", "-rq", "--cached", "--ignore-unmatch", "."], allowFailure: true)
    }

    func exportAndCommit(_ note: String) throws {
      let r = try export(workDir: workDir, to: clone, scrubber: scrubber)
      if report.export == ExportReport() { report.export = r }
      try g.run(["add", "--", "."])
      if !g.succeeds(["diff", "--cached", "--quiet"]) {
        try g.commit("memory: \(note)\n\nShared by \(Brand.productName) \(Brand.version): \(r.written) files written, \(r.unchanged) unchanged.")
        report.commits += 1
      }
    }

    for attempt in 1...3 {
      try exportAndCommit(attempt == 1 ? "update shared memory" : "update shared memory after a concurrent push")
      if remoteHas() {
        // On a conflict in a file both sides changed, the shared copy stands; the import below applies the merge rule
        // against the local memory and the export after it writes the merged result back.
        let rebase = Shell.run("git", ["-C", clone.path, "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false"]
          + g.identity + ["rebase", "-q", "-X", "ours", "origin/\(branch)"], timeout: 120)
        if rebase.status != 0 {
          _ = try? g.run(["rebase", "--abort"], allowFailure: true)
          throw UnderstudyError("sync.rebase", "could not rebase onto origin/\(branch): \(rebase.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
      }
      report.imported = try importShared(from: clone, workDir: workDir)
      try exportAndCommit("merge shared memory")
      // Nothing to share yet (no memory, nobody has pushed): there is no commit to push.
      guard g.succeeds(["rev-parse", "--verify", "-q", "HEAD"]) else { break }
      let push = Shell.run("git", ["-C", clone.path, "push", "-q", "-u", "origin", "\(branch):\(branch)"], timeout: 120)
      if push.status == 0 { report.pushed = true; break }
      if attempt == 3 { throw UnderstudyError("sync.push", "push of \(branch) failed: \(push.stderr.trimmingCharacters(in: .whitespacesAndNewlines))") }
      try g.run(["fetch", "-q", "--prune", "origin"])
    }
    return report
  }
}
