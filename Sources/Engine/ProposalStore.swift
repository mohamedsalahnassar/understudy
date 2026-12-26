// Suggested changes waiting for a human, one file each in <project>/<work dir>/proposals.
import Foundation
import GovernanceKit
import UnderstudyCore

public final class ProposalStore: @unchecked Sendable {
  public let root: URL
  private let folder: URL
  private let lock = NSLock()

  /// `root` is <project>/<work dir>.
  public init(root: URL) {
    self.root = root
    folder = root.appendingPathComponent("proposals")
  }

  /// Stores a proposal. The same change suggested again by a later run is not queued twice while one waits,
  /// and a decision already taken is never overwritten.
  public func add(_ p: Proposal) throws {
    var p = p
    if p.author == nil, Roles.isActive(project: project) { p.author = RoleIdentity.current(directory: project) }   // recorded, not authenticated
    try lock.withLock {
      let existing = all()
      if existing.contains(where: { $0.id == p.id && $0.state != .pending }) { return }
      if existing.contains(where: { $0.id != p.id && $0.state == .pending && Self.same($0, p) }) { return }
      try write(p)
    }
  }

  /// Newest first; nil lists every state.
  public func list(state: ReviewState? = nil) -> [Proposal] {
    lock.withLock { all().filter { state == nil || $0.state == state } }
      .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
  }

  public func get(id: String) -> Proposal? { lock.withLock { all().first { $0.id == id } } }

  /// With a roles file (or an org two-person rule) this checks the reviewer's role and, for a change to an assertion,
  /// needs two distinct reviewers who aren't its author: the first approval is stored and the proposal stays `pending`.
  /// `identity` overrides the recorded identity (tests).
  public func accept(id: String, identity: String? = nil) throws -> Proposal { try review(id, .accepted, identity: identity) }
  public func reject(id: String, identity: String? = nil) throws -> Proposal { try review(id, .rejected, identity: identity) }

  private var project: URL { root.deletingLastPathComponent() }

  private func review(_ id: String, _ state: ReviewState, identity: String?) throws -> Proposal {
    try lock.withLock {
      guard var p = all().first(where: { $0.id == id }) else { throw UnderstudyError("proposal.unknown", "No proposal with id \(id).") }
      guard p.state == .pending else { throw UnderstudyError("proposal.reviewed", "Proposal \(id) is already \(p.state.rawValue).") }
      if state == .accepted {
        switch try ReviewGate.approve(project: project, author: p.author, existing: p.approvals, changesAssertion: AssertionResolver.affects(p, project: project), identity: identity) {
        case .unrestricted: break
        case .approved(let a): p.approvals = a
        case .pending(let a, _):
          p.approvals = a; try write(p)
          Audit.appendIfEnabled(workDir: root, kind: "approval", actor: identity, subject: p.id, detail: ["decision": "first-approval", "item": "proposal", "playbook": p.playbookId])
          return p
        }
      } else { try ReviewGate.reject(project: project, identity: identity) }
      // Memory first: if it can't be written, the proposal stays pending. No decision attached is not an error.
      if state == .accepted { try DecisionMemory.apply(p, workDir: root) } else { try DecisionMemory.discard(p, workDir: root) }
      p.state = state
      p.reviewedAt = Date()
      try write(p)
      Audit.appendIfEnabled(workDir: root, kind: state == .accepted ? "approval" : "rejection", actor: identity, subject: p.id,
                            detail: ["decision": state.rawValue, "item": "proposal", "playbook": p.playbookId, "change": p.kind.rawValue])
      return p
    }
  }

  private static func same(_ a: Proposal, _ b: Proposal) -> Bool {
    a.playbookId == b.playbookId && a.scenario == b.scenario && a.stepText == b.stepText && a.kind == b.kind
      && a.before == b.before && a.after == b.after && a.memoryKey == b.memoryKey && a.playbookEdit == b.playbookEdit
  }

  private func url(_ id: String) -> URL { folder.appendingPathComponent(safeFileName(id) + ".json") }

  private func write(_ p: Proposal) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try EngineJSON.encoder(pretty: true).encode(p).write(to: url(p.id), options: .atomic)
  }

  /// Unreadable files are skipped, not fatal.
  private func all() -> [Proposal] {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "json" }.compactMap {
      (try? Data(contentsOf: $0)).flatMap { try? EngineJSON.decoder().decode(Proposal.self, from: $0) }
    }
  }
}
