// `review export`: accepted proposals and explored cases a person approved become playbook edits on a new branch of the test repo,
// one commit each, with a pull request description in plain Markdown. Nothing is pushed unless `openPR` is set.
//
// The branch is built in a temporary git worktree, so the checkout you work in is never switched or touched.
import Foundation
import GovernanceKit
import UnderstudyCore

public struct ReviewExportOptions: Sendable {
  public var repo: URL
  public var branch: String
  public var base: String?                // default: what the repo's HEAD points at
  public var openPR = false               // push the branch to `origin` and run `gh pr create --draft`
  public var gh = "gh"
  public var again = false                // include what an earlier export already took
  public init(repo: URL, branch: String, base: String? = nil, openPR: Bool = false, gh: String = "gh", again: Bool = false) {
    self.repo = repo; self.branch = branch; self.base = base; self.openPR = openPR; self.gh = gh; self.again = again
  }
}

public struct ReviewExportReport: Sendable {
  public struct Item: Sendable { public var id: String; public var subject: String; public var commit: String }
  public var branch: String
  public var commits: [Item] = []
  public var notExported: [(id: String, why: String)] = []     // accepted, but no edit to make mechanically
  public var bodyPath: URL?
  public var prURL: String?
  public var pushed = false
  public var nothingToExport: Bool { commits.isEmpty && notExported.isEmpty }
}

public enum ReviewExport {
  struct Marker: Codable { var exported: [String: String] = [:] }   // proposal or case id -> branch

  public static func markerURL(_ workDir: URL) -> URL { workDir.appendingPathComponent("review-export.json") }

  /// `project` is the project folder, `workDir` its `.understudy`.
  public static func run(project: URL, workDir: URL, options o: ReviewExportOptions) throws -> ReviewExportReport {
    try Roles.require(.reviewChanges, project: project)           // no roles file: everyone, as before
    let fm = FileManager.default
    guard Git(dir: nil).succeeds(["check-ref-format", "--branch", o.branch]), !o.branch.hasPrefix("-") else {
      throw UnderstudyError("review.branch", "\"\(o.branch)\" is not a usable branch name")
    }
    let g0 = Git(dir: o.repo)
    guard let top = try? g0.run(["rev-parse", "--show-toplevel"]), !top.isEmpty else {
      throw UnderstudyError("review.repo", "\(o.repo.path) is not inside a git repository")
    }
    let repoRoot = URL(fileURLWithPath: top).resolvingSymlinksInPath()
    let g = Git(dir: repoRoot)
    if g.succeeds(["rev-parse", "--verify", "-q", "refs/heads/\(o.branch)"]) {
      throw UnderstudyError("review.branch", "the branch \(o.branch) exists already; pick a new name")
    }

    var marker = (try? Data(contentsOf: markerURL(workDir))).flatMap { try? EngineJSON.decoder().decode(Marker.self, from: $0) } ?? Marker()
    let proposals = ProposalStore(root: workDir).list(state: .accepted).reversed().filter { o.again || marker.exported[$0.id] == nil }
    let cases = approvedCases(project: project).filter { o.again || marker.exported[$0.id] == nil }
    var report = ReviewExportReport(branch: o.branch)
    guard !proposals.isEmpty || !cases.isEmpty else { return report }

    let projectRoot = project.resolvingSymlinksInPath()
    let tree = workDir.appendingPathComponent("review-export").appendingPathComponent("wt-" + UUID().uuidString)
    try fm.createDirectory(at: tree.deletingLastPathComponent(), withIntermediateDirectories: true)
    try g.run(["worktree", "add", "-q", "-b", o.branch, tree.path, o.base ?? "HEAD"])
    let wg = Git(dir: tree)
    var body: [Section] = []
    defer { _ = try? g.run(["worktree", "remove", "--force", tree.path], allowFailure: true); try? fm.removeItem(at: tree) }

    for p in proposals {
      let section = Section(title: "\(p.kind.rawValue): \(p.summary)", proposal: p)
      var s = section
      guard let rel = relativePath(of: p.playbookPath, project: projectRoot, repo: repoRoot) else {
        s.outcome = .manual("the playbook \(p.playbookPath) is not inside this repository"); body.append(s)
        report.notExported.append((p.id, "playbook outside the repository")); continue
      }
      let file = tree.appendingPathComponent(rel)
      guard let text = try? String(contentsOf: file, encoding: .utf8) else {
        s.outcome = .manual("\(rel) does not exist on \(o.base ?? "HEAD")"); body.append(s)
        report.notExported.append((p.id, "playbook missing on the base")); continue
      }
      switch PlaybookEdit.apply(p, to: text) {
      case .edited(let new):
        try new.write(to: file, atomically: true, encoding: .utf8)
        try wg.run(["add", "--", rel])
        try wg.commit(commitMessage(for: p, workDirName: workDir.lastPathComponent, path: rel), paths: [rel])
        let sha = try wg.run(["rev-parse", "--short", "HEAD"])
        s.outcome = .committed(sha, rel); body.append(s)
        report.commits.append(.init(id: p.id, subject: p.summary, commit: sha))
        marker.exported[p.id] = o.branch
      case .manual(let why):
        s.outcome = .manual(why); body.append(s)
        report.notExported.append((p.id, why)); marker.exported[p.id] = o.branch
      }
    }

    for c in cases {
      var s = Section(title: "new playbook: \(c.title)", explored: c)
      let source = projectRoot.appendingPathComponent(c.path)
      guard let data = try? Data(contentsOf: source) else {
        s.outcome = .manual("\(c.path) is not on disk"); body.append(s)
        report.notExported.append((c.id, "playbook missing")); continue
      }
      guard let rel = relativePath(of: c.path, project: projectRoot, repo: repoRoot) else {
        s.outcome = .manual("the playbook \(c.path) is not inside this repository"); body.append(s)
        report.notExported.append((c.id, "playbook outside the repository")); continue
      }
      let dest = tree.appendingPathComponent(rel)
      if let have = try? Data(contentsOf: dest), have != data {
        s.outcome = .manual("\(rel) exists already with other content"); body.append(s)
        report.notExported.append((c.id, "a different playbook of that name exists")); continue
      }
      if (try? Data(contentsOf: dest)) == data { s.outcome = .manual("\(rel) is already in the repository"); body.append(s); continue }
      try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: dest, options: .atomic)
      try wg.run(["add", "--", rel])
      try wg.commit(exploredMessage(c, path: rel), paths: [rel])
      let sha = try wg.run(["rev-parse", "--short", "HEAD"])
      s.outcome = .committed(sha, rel); body.append(s)
      report.commits.append(.init(id: c.id, subject: c.title, commit: sha))
      marker.exported[c.id] = o.branch
    }

    let text = prBody(body, branch: o.branch, workDirName: workDir.lastPathComponent)
    let bodyURL = workDir.appendingPathComponent("review-export").appendingPathComponent(safeFileName(o.branch) + ".md")
    try fm.createDirectory(at: bodyURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: bodyURL, options: .atomic)
    report.bodyPath = bodyURL
    if report.commits.isEmpty {
      // Nothing to put on a branch: don't leave an empty one behind, and don't mark anything as taken.
      _ = try? g.run(["worktree", "remove", "--force", tree.path], allowFailure: true)
      _ = try? g.run(["branch", "-D", o.branch], allowFailure: true)
      return report
    } else {
      try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
      try EngineJSON.encoder(pretty: true).encode(marker).write(to: markerURL(workDir), options: .atomic)
    }

    if o.openPR, !report.commits.isEmpty {
      // Org policy lock: pushing and `gh pr create` reach a remote; both need allowRemoteSync.
      let checks = [Egress.check(.git, (try? g.run(["remote", "get-url", "origin"])) ?? "origin", component: "Engine.ReviewExport"),
                    Egress.check(.process, "gh", component: "Engine.ReviewExport")]
      if let refused = checks.compactMap({ $0 }).first(where: { $0.decision == .blocked }) { throw EgressBlocked(record: refused) }
      try g.run(["push", "-q", "-u", "origin", "\(o.branch):\(o.branch)"])
      report.pushed = true
      let title = report.commits.count == 1 ? "playbooks: \(report.commits[0].subject)" : "playbooks: \(report.commits.count) changes from \(Brand.productName) review"
      var args = ["pr", "create", "--draft", "--title", title, "--body-file", bodyURL.path, "--head", o.branch]
      if let base = o.base { args += ["--base", base] }
      // `gh` takes the repository from the folder it runs in.
      let out = Shell.run("/bin/sh", ["-c", "cd \"$1\" && shift && exec \"$@\"", "sh", repoRoot.path, o.gh] + args, timeout: 120)
      guard out.status == 0 else {
        throw UnderstudyError("review.pr", "the branch is pushed, but `gh pr create` failed: \(out.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
      }
      report.prURL = out.stdout.split(separator: "\n").last.map(String.init)
    }
    return report
  }

  // MARK: Pieces

  /// A case that an agent explored, a person approved and a replay proved.
  struct Explored {
    var id: String, title: String, area: String, path: String, set: String, app: String, message: String
    var weak: [String], comment: String?, approvals: [ReviewApproval]?
  }
  static func approvedCases(project: URL) -> [Explored] {
    let ids = ((try? FileManager.default.contentsOfDirectory(atPath: CaseStore.root(project).path)) ?? []).sorted()
    return ids.compactMap { try? CaseStore(project: project, id: $0).load() }.filter { $0.reviewedAt != nil }.flatMap { set in
      set.cases.compactMap { c in
        guard c.decision == .approved, let r = c.result, r.passed else { return nil }
        return Explored(id: "\(set.id)/\(c.id)", title: c.title, area: c.area, path: r.playbook, set: set.id, app: set.app, message: r.message, weak: r.weak, comment: c.comment, approvals: set.approvals)
      }
    }
  }

  static func relativePath(of path: String, project: URL, repo: URL) -> String? {
    let abs = (path.hasPrefix("/") ? URL(fileURLWithPath: path) : project.appendingPathComponent(path)).resolvingSymlinksInPath().standardizedFileURL.path
    let top = repo.path.hasSuffix("/") ? repo.path : repo.path + "/"
    if abs == repo.path { return "" }
    guard abs.hasPrefix(top) else { return nil }
    return String(abs.dropFirst(top.count))
  }

  static func evidence(_ p: Proposal, workDirName: String) -> [String] {
    p.evidence.map { "\(workDirName)/runs/\(p.runId)/\($0)" }
  }

  static func commitMessage(for p: Proposal, workDirName: String, path: String) -> String {
    var lines = ["playbooks: " + String(p.summary.prefix(68)), "",
                 "Proposal \(p.id) (\(p.kind.rawValue)), from run \(p.runId).",
                 "Playbook: \(path) · Scenario: \(p.scenario) · Step: \(p.stepText)"]
    if let b = p.before { lines.append("Before: \(b)") }
    if let a = p.after { lines.append("After: \(a)") }
    if let e = p.playbookEdit { lines.append("Edit: \(e)") }
    let ev = evidence(p, workDirName: workDirName)
    if !ev.isEmpty { lines.append("Evidence: " + ev.joined(separator: ", ")) }
    return lines.joined(separator: "\n")
  }

  static func exploredMessage(_ c: Explored, path: String) -> String {
    var lines = ["playbooks: add \(c.title)", "", "Case \(c.id), explored by an agent in \(c.app); approved by a person.", "Journey: \(c.area)", "Replay: \(c.message)"]
    if let a = c.approvals, !a.isEmpty { lines.append("Approved by: " + a.map(\.identity).joined(separator: ", ")) }
    if !c.weak.isEmpty { lines.append("Weak check: " + c.weak.joined(separator: "; ")) }
    if let n = c.comment, !n.isEmpty { lines.append("Reviewer's note: \(n)") }
    lines.append("File: \(path)")
    return lines.joined(separator: "\n")
  }

  struct Section {
    enum Outcome { case committed(String, String), manual(String) }
    var title: String
    var proposal: Proposal?
    var explored: Explored?
    var outcome: Outcome = .manual("")
    init(title: String, proposal: Proposal) { self.title = title; self.proposal = proposal }
    init(title: String, explored: Explored) { self.title = title; self.explored = explored }
  }

  static func prBody(_ sections: [Section], branch: String, workDirName: String) -> String {
    let done = sections.filter { if case .committed = $0.outcome { return true } else { return false } }
    var out = ["## Summary", "",
               "\(done.count) change\(done.count == 1 ? "" : "s") to playbooks, from proposals and explored cases a person approved in \(Brand.productName). One commit each; each message cites the run and the evidence.", ""]
    let manual = sections.count - done.count
    if manual > 0 { out += ["\(manual) more accepted item\(manual == 1 ? "" : "s") could not be turned into an edit by itself; see \"Needs a manual edit\".", ""] }
    for s in done {
      guard case .committed(let sha, let path) = s.outcome else { continue }
      out += ["### \(s.title)", "", "Commit `\(sha)` · `\(path)`", ""]
      out += details(s, workDirName: workDirName)
    }
    if manual > 0 {
      out += ["## Needs a manual edit", ""]
      for s in sections { if case .manual(let why) = s.outcome {
        out += ["### \(s.title)", "", why.isEmpty ? "" : "Not exported: \(why).", ""]
        out += details(s, workDirName: workDirName)
      } }
    }
    out += ["---", "Generated by `\(Brand.cliName) review export` on branch `\(branch)`. Evidence paths are in the project that ran the tests; no screenshots are committed."]
    return out.joined(separator: "\n") + "\n"
  }

  static func details(_ s: Section, workDirName: String) -> [String] {
    var out: [String] = []
    if let p = s.proposal {
      out += ["- Run: `\(p.runId)` · Proposal: `\(p.id)`", "- Where: `\(p.playbookPath)` · \(p.scenario) · \(p.stepText)"]
      if let b = p.before { out += ["- Before: \(b)"] }
      if let a = p.after { out += ["- After: \(a)"] }
      if let e = p.playbookEdit { out += ["- Suggested edit: \(e)"] }
      let ev = evidence(p, workDirName: workDirName)
      if !ev.isEmpty { out += ["- Evidence:"] + ev.map { "  - `\($0)`" } }
    }
    if let c = s.explored {
      out += ["- Case: `\(c.id)` · Journey: \(c.area)", "- Replay: \(c.message)"]
      if !c.weak.isEmpty { out += ["- Weak check: " + c.weak.joined(separator: "; ")] }
    }
    return out + [""]
  }
}

/// Playbook text edits a proposal suggests, applied only where they are mechanical.
enum PlaybookEdit {
  enum Result { case edited(String), manual(String) }

  static let stepLine = try! NSRegularExpression(pattern: #"^(\s*(?:[*-]\s+)?(?:Given|When|Then|And|But|\*)\s+)(.*?)\s*$"#)
  static let scenarioLine = try! NSRegularExpression(pattern: #"^\s*(?:#{1,6}\s*)?Scenario(?: Outline)?:\s*(.*?)\s*$"#)
  static let anyHeading = try! NSRegularExpression(pattern: #"^\s*(?:#{1,6}\s*)?(?:Scenario(?: Outline)?|Feature|Background|Rule):"#)

  static func apply(_ p: Proposal, to text: String) -> Result {
    guard let edit = p.playbookEdit?.trimmingCharacters(in: .whitespacesAndNewlines), !edit.isEmpty else {
      return .manual("the proposal changes remembered decisions only; share them with `memory sync`")
    }
    let lowered = edit.lowercased()
    enum Op { case replace(String), insertBefore(String), remove }
    let op: Op
    if lowered.hasPrefix("change this step to:") { op = .replace(String(edit.dropFirst("change this step to:".count)).trimmingCharacters(in: .whitespaces)) }
    else if lowered.hasPrefix("add before this step:") { op = .insertBefore(String(edit.dropFirst("add before this step:".count)).trimmingCharacters(in: .whitespaces)) }
    else if lowered == "remove this step" { op = .remove }
    else { return .manual("the suggested edit needs a person's judgement: \(edit)") }

    var lines = text.components(separatedBy: "\n")
    guard let i = locate(p, in: lines) else { return .manual("the step \"\(p.stepText)\" was not found in the playbook") }
    let ns = lines[i] as NSString
    guard let m = stepLine.firstMatch(in: lines[i], range: NSRange(location: 0, length: ns.length)) else { return .manual("the step line has an unexpected shape") }
    let prefix = ns.substring(with: m.range(at: 1))
    func withKeyword(_ new: String) -> String {
      stepLine.firstMatch(in: new, range: NSRange(location: 0, length: (new as NSString).length)) != nil ? bullet(of: prefix) + new : prefix + new
    }
    switch op {
    case .replace(let new):
      guard !new.isEmpty else { return .manual("empty replacement") }
      lines[i] = withKeyword(new)
    case .insertBefore(let new):
      guard !new.isEmpty else { return .manual("empty step") }
      lines.insert(withKeyword(new), at: i)
    case .remove:
      lines.remove(at: i)
    }
    return .edited(lines.joined(separator: "\n"))
  }

  /// The indentation and list marker of a step line, without its keyword.
  private static func bullet(of prefix: String) -> String {
    let ns = prefix as NSString
    let m = try! NSRegularExpression(pattern: #"^\s*(?:[*-]\s+)?"#).firstMatch(in: prefix, range: NSRange(location: 0, length: ns.length))
    return m.map { ns.substring(with: $0.range) } ?? ""
  }

  /// The line of the step: inside the named scenario if there is one, else anywhere. Only an exact, unique match counts.
  static func locate(_ p: Proposal, in lines: [String]) -> Int? {
    func stepText(_ line: String) -> String? {
      let ns = line as NSString
      return stepLine.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 2)) }
    }
    let wanted = p.stepText.trimmingCharacters(in: .whitespacesAndNewlines)
    var ranges: [Range<Int>] = []
    var start: Int?
    for (n, l) in lines.enumerated() {
      let r = NSRange(location: 0, length: (l as NSString).length)
      if anyHeading.firstMatch(in: l, range: r) != nil {
        if let s = start { ranges.append(s..<n); start = nil }
        if let m = scenarioLine.firstMatch(in: l, range: r), scenarioName((l as NSString).substring(with: m.range(at: 1)), matches: p.scenario) { start = n }
      }
    }
    if let s = start { ranges.append(s..<lines.count) }
    let scope = ranges.isEmpty ? [0..<lines.count] : ranges
    let hits = scope.flatMap { $0 }.filter { stepText(lines[$0]) == wanted }
    return hits.count == 1 ? hits[0] : nil
  }

  /// Outline rows are named "<scenario> [row N]" in results.
  private static func scenarioName(_ line: String, matches name: String) -> Bool {
    let base = name.replacingOccurrences(of: #" \[row \d+\]$"#, with: "", options: .regularExpression)
    return line == name || line == base
  }
}
