// The cases an agent found in one app, what a person decided about each, and the playbook that came of it. Kept in
// `<work dir>/explore/<id>/cases.json`, so the page, the agent and a later session all see the same.
import Foundation
import GovernanceKit
import PlaybookKit
import ReportKit
import UnderstudyCore

public struct ExploredCase: Codable, Sendable {
  public enum Decision: String, Codable, Sendable { case undecided, approved, rejected }
  public struct Result: Codable, Sendable {
    public var passed: Bool
    public var message: String
    public var weak: [String]
    public var playbook: String
    public var runDir: String
    /// The final screen of the replay, copied into `screens/`.
    public var picture: String?
    public var at: Date
    public init(passed: Bool, message: String, weak: [String], playbook: String, runDir: String, picture: String?, at: Date) {
      self.passed = passed; self.message = message; self.weak = weak; self.playbook = playbook; self.runDir = runDir; self.picture = picture; self.at = at
    }
  }
  public var id: String
  public var title: String
  /// The journey or part of the app it belongs to.
  public var area: String
  public var kind: String
  public var priority: Int
  public var why: String
  public var expected: String
  public var steps: [String]
  /// The steps are exactly what worked on the device from a clean start.
  public var walked: Bool
  public var pictures: [String]
  /// What the agent is unsure of.
  public var doubts: [String]
  /// What code found wrong with its checks.
  public var weak: [String]
  public var interruptions: String
  public var decision: Decision = .undecided
  public var comment: String?
  /// A person changed the title, the steps or the expected result, or wrote the case.
  public var amended = false
  public var addedByReviewer = false
  public var result: Result?

  public init(id: String, title: String, area: String, kind: String, priority: Int, why: String, expected: String, steps: [String], walked: Bool, pictures: [String],
              doubts: [String], weak: [String], interruptions: String, decision: Decision = .undecided, comment: String? = nil, amended: Bool = false, addedByReviewer: Bool = false) {
    self.id = id; self.title = title; self.area = area; self.kind = kind; self.priority = priority; self.why = why; self.expected = expected; self.steps = steps
    self.walked = walked; self.pictures = pictures; self.doubts = doubts; self.weak = weak; self.interruptions = interruptions
    self.decision = decision; self.comment = comment; self.amended = amended; self.addedByReviewer = addedByReviewer
  }
}

public struct CaseSet: Codable, Sendable {
  public var id: String
  public var app: String
  public var platform: Platform
  public var device: String?
  public var createdAt: Date
  public var summary: String?
  public var cases: [ExploredCase] = []
  /// When the person last pressed Done; nil while there is something to review.
  public var reviewedAt: Date?
  /// With a roles file or an organisation's two-person rule: who explored, and who pressed Done on the cases as they are now.
  public var author: String?
  public var approvals: [ReviewApproval]?

  public var isFinished: Bool {
    reviewedAt != nil && cases.allSatisfy { $0.decision != .approved || $0.result?.passed == true }
  }
}

/// Reads and writes on every call: the page may be served by another process than the agent's.
public struct CaseStore: Sendable {
  public let folder: URL
  public let project: URL
  public static func root(_ project: URL) -> URL { project.appendingPathComponent(Brand.workDirName).appendingPathComponent("explore") }
  public init(project: URL, id: String) { self.project = project; folder = Self.root(project).appendingPathComponent(id) }

  public static func create(project: URL, app: String, platform: Platform, device: String?, now: Date = Date()) throws -> CaseStore {
    let dir = try Runner.makeRunDir(root: root(project), playbookId: safeFileName(app), at: now)
    let s = CaseStore(project: project, id: dir.lastPathComponent)
    var set = CaseSet(id: dir.lastPathComponent, app: app, platform: platform, device: device, createdAt: now)
    if Roles.isActive(project: project) { set.author = RoleIdentity.current(directory: project) }   // recorded, not authenticated
    try s.save(set)
    return s
  }
  /// The newest set, of one app when given.
  public static func latest(project: URL, app: String? = nil) -> CaseStore? {
    let all = ((try? FileManager.default.contentsOfDirectory(atPath: root(project).path)) ?? []).sorted(by: >)
    return all.lazy.map { CaseStore(project: project, id: $0) }.first { s in (try? s.load()).map { app == nil || $0.app == app } == true }
  }

  private var file: URL { folder.appendingPathComponent("cases.json") }
  public var report: URL { folder.appendingPathComponent("report.html") }
  public func load() throws -> CaseSet { try EngineJSON.decoder().decode(CaseSet.self, from: Data(contentsOf: file)) }

  /// Under a lock file, so that the page and the agent can't undo each other's changes.
  @discardableResult
  public func change<T>(_ f: (inout CaseSet) throws -> T) throws -> T {
    let fd = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { throw UnderstudyError("cases", "cannot write in \(folder.path)") }
    flock(fd, LOCK_EX)
    defer { flock(fd, LOCK_UN); close(fd) }
    var set = try load()
    let out = try f(&set)
    try save(set)
    return out
  }
  private func save(_ set: CaseSet) throws {
    let json = try EngineJSON.encoder(pretty: true).encode(set)
    try json.write(to: file, options: .atomic)
    // The report can be opened by itself; it then only shows.
    let page = CaseReviewPage.html(title: "\(set.app) test cases", state: String(decoding: try EngineJSON.encoder().encode(set), as: UTF8.self))
    try Data(page.utf8).write(to: report, options: .atomic)
  }

  // MARK: The reviewer

  public struct Edit: Codable, Sendable {
    public var id: String?
    public var title: String?, expected: String?, comment: String?
    public var steps: [String]?
    public var priority: Int?
    public var decision: ExploredCase.Decision?
    public init(id: String? = nil, title: String? = nil, expected: String? = nil, comment: String? = nil, steps: [String]? = nil, priority: Int? = nil,
                decision: ExploredCase.Decision? = nil) {
      self.id = id; self.title = title; self.expected = expected; self.comment = comment; self.steps = steps; self.priority = priority; self.decision = decision
    }
  }

  /// A change made on the page. Without an id it is a new case, which counts as approved.
  public func apply(_ e: Edit) throws -> CaseSet {
    func clean(_ s: String?, _ max: Int = 2000) -> String? { s.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(max)) } }
    let steps = e.steps.map { $0.prefix(100).compactMap { clean($0, 500) }.filter { !$0.isEmpty } }
    try change { set in
      guard let id = e.id else {
        guard let t = clean(e.title, 200), !t.isEmpty else { throw UnderstudyError("cases", "a case needs a title") }
        set.cases.append(ExploredCase(id: Self.nextId(set), title: t, area: "Added in the review", kind: "other", priority: e.priority ?? 2, why: "", expected: clean(e.expected) ?? "",
                                      steps: steps ?? [], walked: false, pictures: [], doubts: [], weak: [], interruptions: "", decision: .approved,
                                      comment: clean(e.comment), amended: true, addedByReviewer: true))
        set.reviewedAt = nil; set.approvals = nil
        return
      }
      guard let i = set.cases.firstIndex(where: { $0.id == id }) else { throw UnderstudyError("cases", "no case \(id)") }
      var c = set.cases[i]
      if let t = clean(e.title, 200), !t.isEmpty, t != c.title { c.title = t; c.amended = true }
      if let x = clean(e.expected), x != c.expected { c.expected = x; c.amended = true }
      if let s = steps, s != c.steps { c.steps = s; c.amended = true; c.walked = false; c.weak = []; c.result = nil }
      if let k = clean(e.comment), k != c.comment ?? "" { c.comment = k.isEmpty ? nil : k; c.result = nil }
      if let p = e.priority, (1...3).contains(p) { c.priority = p }
      if let d = e.decision { c.decision = d }
      set.cases[i] = c
      set.reviewedAt = nil; set.approvals = nil
    }
    return try load()
  }

  /// Done was pressed. Approving tests needs the reviewer's role where roles are used, and two people where that is the rule:
  /// then the first Done is recorded and the review stays open. Returns what is still missing, nil when nothing is.
  @discardableResult
  public func finishReview(identity: String? = nil) throws -> String? {
    let work = project.appendingPathComponent(Brand.workDirName)
    return try change { set in
      if set.cases.contains(where: { $0.decision == .approved }) {
        switch try ReviewGate.approve(project: project, author: set.author, existing: set.approvals, changesAssertion: true, identity: identity) {
        case .unrestricted: break
        case .approved(let a): set.approvals = a
        case .pending(let a, let n):
          set.approvals = a
          Audit.appendIfEnabled(workDir: work, kind: "approval", actor: identity, subject: set.id, detail: ["decision": "first-approval", "item": "explored cases"])
          return "Your approval is recorded, \(a.count) of \(n). Another person has to open this review with \(Brand.cliName) discover review and press Done too."
        }
      } else { try ReviewGate.reject(project: project, identity: identity) }
      set.reviewedAt = Date()
      Audit.appendIfEnabled(workDir: work, kind: "approval", actor: identity, subject: set.id,
                            detail: ["decision": "accepted", "item": "explored cases", "cases": set.cases.filter { $0.decision == .approved }.map(\.id).joined(separator: " ")])
      return nil
    }
  }

  static func nextId(_ set: CaseSet) -> String { "C\((set.cases.compactMap { Int($0.id.dropFirst()) }.max() ?? 0) + 1)" }

  // MARK: The agent

  /// Adds a case, or replaces an undecided one of the same id. A decision is a person's: a decided case stays as it is.
  public func put(_ c: ExploredCase, replacing id: String?) throws -> ExploredCase {
    try change { set in
      var c = c
      if let id {
        guard let i = set.cases.firstIndex(where: { $0.id == id }) else { throw UnderstudyError("cases", "no case \(id)") }
        guard set.cases[i].decision == .undecided else { throw UnderstudyError("cases", "case \(id) is \(set.cases[i].decision.rawValue) already; only a person can change it now") }
        c.id = id; set.cases[i] = c
      } else { c.id = Self.nextId(set); set.cases.append(c) }
      set.reviewedAt = nil; set.approvals = nil
      return c
    }
  }

  /// The playbook of an approved case. The front-matter is written by code: only the steps and the notes are the agent's.
  public func playbookText(_ c: ExploredCase, set: CaseSet, title: String, steps: [String], notes: String?, interruptions: String, data: [String: String]) -> String {
    var s = "---\nid: \(Self.slug(c, set))\ntitle: \(PlaybookText.quoted(title))\napp:\n  \(set.platform.rawValue): \(set.app)\ntags: [explored, \(Self.word(c.kind))]\n"
    if !data.isEmpty { s += "data:\n" + data.keys.sorted().map { "  \($0): \(PlaybookText.quoted(data[$0]!))" }.joined(separator: "\n") + "\n" }
    s += "reset: perScenario\n" + interruptions
    s += "source: \"explored \(set.id), case \(c.id), approved by a person\"\n---\n"
    let one = { (t: String) in t.split(whereSeparator: \.isNewline).joined(separator: " ") }
    s += "# Feature: \(one(c.area))\n\n## Scenario: \(one(title))\n\n* Given the app is launched\n"
    var previous = ""
    for t in steps.map(LiveSession.bare) {
      let keyword = LiveSession.isCheck(t) ? "Then" : "When"
      s += "* \(keyword == previous ? "And" : keyword) \(one(t))\n"
      previous = keyword
    }
    if let n = notes?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty {
      s += "\n## Notes for the agent\n\n" + n.split(separator: "\n").map { "> \($0)" }.joined(separator: "\n") + "\n"
    }
    return s
  }
  private static func word(_ s: String) -> String { safeFileName(s.lowercased()) }
  /// Unique by the set and the case, and readable.
  static func slug(_ c: ExploredCase, _ set: CaseSet) -> String {
    let words = c.title.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
    let short = String(words).split(separator: "-").prefix(6).joined(separator: "-")
    return "\(set.id.prefix(15))-\(c.id.lowercased())" + (short.isEmpty ? "" : "-\(short)")
  }
  public func playbookURL(_ c: ExploredCase, set: CaseSet) -> URL {
    // A title changed later must not leave two playbooks of one case.
    if let r = c.result { return project.appendingPathComponent(r.playbook) }
    return project.appendingPathComponent("playbooks/explored/\(Self.slug(c, set))\(Brand.playbookExtension)")
  }
}

enum PlaybookText {
  /// A step is one line. Texts are compared with any run of spaces and line breaks as one space, so nothing is lost.
  static func oneLine(_ s: String) -> String {
    s.contains(where: \.isNewline) ? s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ") : s
  }

  /// For the front-matter.
  static func quoted(_ s: String) -> String {
    let d = (try? JSONEncoder().encode(oneLine(s))).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    return d.replacingOccurrences(of: "\\/", with: "/")
  }
}
