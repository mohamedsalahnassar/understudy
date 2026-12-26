// Policy: deny globs, read-only by default, environment gate, confirm list. Every decision is a text for ToolCallRecord.policy.
import Foundation
import UnderstudyCore

public struct PolicyDecision: Sendable {
  public var allowed: Bool
  public var text: String
}

public struct PolicyEngine: Sendable {
  public var config: ToolPolicyConfig
  public var environment: String?
  public var approvals: [String]

  public init(config: ToolPolicyConfig, environment: String?, approvals: [String] = []) {
    self.config = config; self.environment = environment; self.approvals = approvals
  }

  struct Condition { var negate: Bool; var values: [String]; var raw: String }

  /// `env in (a, b)`, `env == a`, `env != a`.
  static func parseCondition(_ raw: String) -> Condition? {
    let s = raw.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("env"), let r = s.range(of: " in ", options: []) {
      let inner = s[r.upperBound...].trimmingCharacters(in: .whitespaces)
      guard inner.hasPrefix("("), inner.hasSuffix(")") else { return nil }
      let vals = inner.dropFirst().dropLast().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
      return vals.isEmpty ? nil : Condition(negate: false, values: vals, raw: s)
    }
    for (op, neg) in [("==", false), ("!=", true)] {
      let parts = s.components(separatedBy: op)
      if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "env" {
        return Condition(negate: neg, values: [parts[1].trimmingCharacters(in: .whitespaces)], raw: s)
      }
    }
    return nil
  }

  /// The bare tool name after the source prefix: "shop-api.cancel_order" -> "cancel_order".
  static func bare(_ qualified: String) -> String { qualified.split(separator: ".", maxSplits: 1).last.map(String.init) ?? qualified }

  func matches(_ patterns: [String], _ tool: String) -> String? {
    patterns.first { globMatch($0, tool) || globMatch($0, Self.bare(tool)) }
  }

  /// A denied tool is neither listed nor callable.
  public func isDenied(_ tool: String) -> String? { matches(config.deny, tool) }

  public func decide(_ spec: ToolSpec) -> PolicyDecision {
    let name = spec.name
    if let g = isDenied(name) { return PolicyDecision(allowed: false, text: "denied: matches deny \(g)") }
    let approved = matches(approvals, name) != nil
    let preapproved = matches(config.ciPreapproved, name) != nil
    let env = environment ?? "(none)"
    if !spec.readOnly {
      for raw in config.mutatingRequires {
        guard let c = Self.parseCondition(raw) else { continue }
        let inSet = environment.map { c.values.contains($0) } ?? false
        if inSet == c.negate {
          return PolicyDecision(allowed: false, text: "denied: mutating tool needs \(c.raw); active environment is \(env)")
        }
      }
    }
    if let g = matches(config.confirm, name) {
      if approved { return PolicyDecision(allowed: true, text: "allowed: confirm \(g) approved by caller") }
      if preapproved { return PolicyDecision(allowed: true, text: "allowed: confirm \(g) pre-approved for CI") }
      return PolicyDecision(allowed: false, text: "denied: \(name) needs confirmation (matches confirm \(g)); pass --approve \(name) or list it in ci_preapproved")
    }
    if spec.readOnly { return PolicyDecision(allowed: true, text: "allowed: read-only") }
    if approved { return PolicyDecision(allowed: true, text: "allowed: mutating, approved by caller in \(env)") }
    if preapproved { return PolicyDecision(allowed: true, text: "allowed: mutating, pre-approved for CI in \(env)") }
    if config.readOnlyByDefault {
      // A satisfied environment gate is the permission: `mutating_requires: [env in (staging)]` says where writes are fine.
      if !config.mutatingRequires.isEmpty { return PolicyDecision(allowed: true, text: "allowed: mutating in \(env)") }
      return PolicyDecision(allowed: false, text: "denied: \(name) is mutating and the policy is read-only by default; pass --approve \(name) or set mutating_requires")
    }
    return PolicyDecision(allowed: true, text: "allowed: mutating in \(env)")
  }
}
