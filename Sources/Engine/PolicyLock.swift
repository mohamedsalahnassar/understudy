// The org policy caps runs, its egress log goes into the run folder, and the action guard
// covers tool calls. Nothing here does anything without an org policy, except the tool guard, which applies the
// existing `deny_actions` / discovery `forbidden` rules to tool names too.
import Foundation
import GovernanceKit
import ToolKit
import UnderstudyCore

public enum EngineGovernance {
  /// An org policy is in force. Its egress log follows one run at a time.
  public static var isLocked: Bool { PolicyContext.gate != nil }
  /// Called by the runner of the top-level run once its folder exists.
  static func attach(runDir: URL) { PolicyContext.gate?.log.attach(runDir.appendingPathComponent("egress.jsonl")) }

  /// Adds the egress counts and the policy notes to the result, and a `policy` audit record when the audit log is on.
  /// No policy: the result is left exactly as it was.
  static func finish(_ result: inout RunResult, workDir: URL) {
    guard let gate = PolicyContext.gate else { return }
    let counts = gate.log.counts()
    result.egress = counts
    let notes = gate.log.takeNotes()
    if !notes.isEmpty { result.warnings = (result.warnings ?? []) + notes }
    guard let lock = PolicyContext.lock else { return }
    result.environment["orgPolicy"] = lock.policy.organisation; result.environment["orgPolicyHash"] = lock.hash
    Audit.appendIfEnabled(workDir: workDir, kind: "policy", subject: result.runId, detail: [
      "event": "org-policy", "organisation": lock.policy.organisation, "hash": lock.hash, "cap": lock.cap.rawValue,
      "policy": result.modelPolicy, "lowered": notes.isEmpty ? "no" : "yes",
      "egressAttempted": String(counts["attempted"] ?? 0), "egressBlocked": String(counts["blocked"] ?? 0)])
  }

  /// The policy a run may use, after the org cap. Throws when the org policy is present but invalid.
  public static func cap(_ request: inout RunRequest) throws {
    let (p, note) = try PolicyContext.cap(request.policy)
    request.policy = p
    if let note { PolicyContext.gate?.log.note(note) }
  }

  /// Org `denyActions` as deny rules for the action guard (UI actions and tools).
  public static var orgRules: [ForbiddenRule] {
    PolicyContext.denyActions.map { ForbiddenRule(pattern: $0, reason: "forbidden by the org policy", source: "org-policy") }
  }
}

/// Every tool call of a run passes the action guard first: a deny rule that matches the tool's name (qualified or bare)
/// or its annotations (`destructive`, `mutating`) refuses the call; a confirm rule asks, and a decline refuses it.
/// Setup, teardown, the planner and typed checks all call through here.
public final class GuardedToolCatalog: ToolCatalog, @unchecked Sendable {
  let base: ToolCatalog
  let guardian: RuleGuard
  let confirm: @Sendable (String) -> Bool

  public init(_ base: ToolCatalog, rules: [ForbiddenRule], confirm: @escaping @Sendable (String) -> Bool) {
    // Rules limited to some roles (button, link…) are about UI controls, not tools.
    self.base = base; self.guardian = RuleGuard(rules: rules.filter { $0.roles == nil }); self.confirm = confirm
  }

  public func tools() async throws -> [ToolSpec] { try await base.tools() }
  public func search(_ query: String, prefer: [String], limit: Int) async throws -> [ToolSpec] {
    try await base.search(query, prefer: prefer, limit: limit)
  }

  public func call(_ tool: String, argumentsJSON: String, purpose: ToolCallPurpose) async -> ToolCallRecord {
    let spec = try? await base.tools().first { $0.name == tool }
    var annotations: [String] = []
    if spec?.destructive == true { annotations.append("destructive") }
    if let s = spec, !s.readOnly { annotations.append("mutating") }
    let (decision, rule) = guardian.checkTool(name: tool, annotations: annotations)
    if let rule, decision != .allowed {
      let ok = decision == .confirmed && confirm("The rule \"\(rule.pattern)\" (\(rule.reason)) matches the tool \(tool). Call it anyway?")
      if !ok {
        let why = "denied: action guard rule \"\(rule.pattern)\" (\(rule.source ?? "rules"): \(rule.reason))"
        return ToolCallRecord(id: String(UUID().uuidString.prefix(8)).lowercased(), tool: tool, purpose: purpose, argumentsJSON: "{}",
                              ok: false, error: why, policy: why, attempts: 0, startedAt: Date(), durationMs: 0)
      }
    }
    return await base.call(tool, argumentsJSON: argumentsJSON, purpose: purpose)
  }
}

extension ToolAccess {
  /// The same access with its catalogue behind the action guard.
  func guarded(rules: [ForbiddenRule], confirm: @escaping @Sendable (String) -> Bool) -> ToolAccess {
    guard let c = catalog, !(c is GuardedToolCatalog) else { return self }
    var a = self
    a.catalog = GuardedToolCatalog(c, rules: rules, confirm: confirm)
    return a
  }
}
