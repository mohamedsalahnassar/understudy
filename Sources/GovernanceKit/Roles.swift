// Roles and two-person review. Inactive unless `<project>/.suite/roles.yaml` exists:
// with no roles file everyone can do everything, as before. Identities are recorded, not authenticated (no SSO here).
import Foundation
import UnderstudyCore
import Yams

public enum Permission: String, Sendable {
  case reviewChanges     // proposals accept|reject, review export
  case startRun          // run --ci
  case readOnly          // audit, verify, report
  case editPolicy        // policy files

  public var allowedRoles: Set<Role> {
    switch self {
    case .reviewChanges: [.reviewer, .admin]
    case .startRun: [.runner, .admin]
    case .readOnly: Set(Role.allCases)
    case .editPolicy: [.admin]
    }
  }
  /// For refusal messages: what the person tried to do.
  public var action: String {
    switch self {
    case .reviewChanges: "accept or reject changes"
    case .startRun: "start CI runs"
    case .readOnly: "read audit data and reports"
    case .editPolicy: "edit policy files"
    }
  }
}

/// The content of `.suite/roles.yaml`.
public struct RolesFile: Codable, Sendable {
  public var twoPersonForAssertions: Bool?
  public var assignments: [RoleAssignment]
  public init(twoPersonForAssertions: Bool? = nil, assignments: [RoleAssignment]) {
    self.twoPersonForAssertions = twoPersonForAssertions; self.assignments = assignments
  }
}

public enum RoleIdentity {
  /// How an identity is labelled wherever it is shown: nothing proves it.
  public static let label = "recorded, self-asserted"

  /// `<PREFIX>IDENTITY` (for CI and tests), else `git config user.email`, else the macOS user.
  public static func current(directory: URL? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
    if let v = environment[envName("IDENTITY")], !v.trimmingCharacters(in: .whitespaces).isEmpty { return v.trimmingCharacters(in: .whitespaces) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["config", "user.email"]
    if let d = directory, FileManager.default.fileExists(atPath: d.path) { p.currentDirectoryURL = d }
    let out = Pipe(); p.standardOutput = out; p.standardError = FileHandle.nullDevice
    if (try? p.run()) != nil {
      let data = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
      let email = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      if p.terminationStatus == 0, !email.isEmpty { return email }
    }
    return NSUserName()
  }

  public static func same(_ a: String, _ b: String) -> Bool {
    a.trimmingCharacters(in: .whitespaces).lowercased() == b.trimmingCharacters(in: .whitespaces).lowercased()
  }

  /// `UNDERSTUDY_<suffix>`, derived from the brand like every other variable the product reads.
  public static func envName(_ suffix: String) -> String {
    String(Brand.cliName.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }) + "_" + suffix
  }
}

public enum Roles {
  public static func fileURL(project: URL) -> URL { project.appendingPathComponent(".suite").appendingPathComponent("roles.yaml") }
  public static func isActive(project: URL) -> Bool { FileManager.default.fileExists(atPath: fileURL(project: project).path) }

  /// nil when there is no roles file. A file that can't be read refuses everything (fail closed).
  public static func load(project: URL) throws -> RolesFile? {
    let url = fileURL(project: project)
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    do {
      let text = try String(contentsOf: url, encoding: .utf8)
      return try YAMLDecoder().decode(RolesFile.self, from: text)
    } catch {
      throw UnderstudyError("rbac.file", "\(url.path) can't be read (\(error)); every role-controlled action is refused until it is fixed")
    }
  }

  public static func roles(of identity: String, in file: RolesFile) -> Set<Role> {
    Set(file.assignments.filter { RoleIdentity.same($0.identity, identity) }.flatMap(\.roles))
  }

  /// Throws a refusal naming the missing role when a roles file exists and `identity` lacks every allowed role.
  public static func require(_ permission: Permission, project: URL, identity: String? = nil) throws {
    guard let file = try load(project: project) else { return }
    let who = identity ?? RoleIdentity.current(directory: project)
    let have = roles(of: who, in: file)
    guard have.isDisjoint(with: permission.allowedRoles) else { return }
    let need = Role.allCases.filter { permission.allowedRoles.contains($0) && $0 != .author }.map(\.rawValue)
    let missing = permission == .readOnly ? "any role" : "the role " + need.joined(separator: " or ")
    let has = have.isEmpty ? "no role" : "the role" + (have.count > 1 ? "s " : " ") + have.map(\.rawValue).sorted().joined(separator: ", ")
    throw UnderstudyError("rbac.denied", "\(who) (\(RoleIdentity.label)) has \(has) in \(fileURL(project: project).path), but to \(permission.action) needs \(missing).")
  }

  /// The signed org policy's `requireTwoPersonForAssertions` (false when no valid org policy is present).
  public static var orgPolicyRequiresTwoPerson: Bool { OrgPolicyLoader.process.lock?.policy.requireTwoPersonForAssertions ?? false }

  /// `orgRequires` is injected by tests; nil reads the process's org policy.
  public static func twoPersonRequired(project: URL, orgRequires: Bool? = nil) -> Bool {
    if let f = try? load(project: project), f.twoPersonForAssertions == true { return true }
    return orgRequires ?? orgPolicyRequiresTwoPerson
  }
}

// MARK: - Two-person review

/// Does a change touch an assertion? A `Then` step, a typed check (`[id]`), or `assertions:` front matter.
/// A step that starts with And/But after a Then can't be told from the step text alone; reviewers see the playbook.
public enum AssertionChange {
  public static func isAssertionLine(_ raw: String) -> Bool {
    var line = raw.trimmingCharacters(in: .whitespaces)
    while let c = line.first, c == "-" || c == "*" || c == "+" { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
    let lower = line.lowercased()
    if lower.hasPrefix("then ") || lower == "then" || lower.hasPrefix("assertions:") { return true }
    for kw in ["and ", "but "] where lower.hasPrefix(kw) {
      let rest = line.dropFirst(kw.count).trimmingCharacters(in: .whitespaces)
      if rest.hasPrefix("[") { return true }
    }
    return line.hasPrefix("[")
  }
  public static func affects(_ p: Proposal) -> Bool {
    if isAssertionLine(p.stepText) { return true }
    return [p.playbookEdit, p.after, p.before].compactMap { $0 }.contains { $0.split(whereSeparator: \.isNewline).contains { isAssertionLine(String($0)) } }
  }
  public static func affects(playbookText: String) -> Bool { playbookText.split(whereSeparator: \.isNewline).contains { isAssertionLine(String($0)) } }
}

public enum ReviewGate {
  public static let requiredApprovals = 2
  public enum Outcome: Sendable {
    case unrestricted                              // no roles file and no org rule: today's behaviour, nothing recorded
    case approved([ReviewApproval])                // the decision may be applied
    case pending([ReviewApproval], required: Int)  // approval recorded; the change stays pending
  }

  /// Checks the reviewer's role, applies the two-person rule and returns what to store.
  /// `author` is the recorded identity of whoever caused the change (never one of the two approvers).
  public static func approve(project: URL, author: String?, existing: [ReviewApproval]?, changesAssertion: Bool,
                             identity: String? = nil, orgRequiresTwoPerson: Bool? = nil, now: Date = Date()) throws -> Outcome {
    let rolesOn = Roles.isActive(project: project), two = changesAssertion && Roles.twoPersonRequired(project: project, orgRequires: orgRequiresTwoPerson)
    guard rolesOn || two else { return .unrestricted }
    let who = identity ?? RoleIdentity.current(directory: project)
    try Roles.require(.reviewChanges, project: project, identity: who)
    var all = existing ?? []
    guard two else { all.append(ReviewApproval(identity: who, at: now)); return .approved(all) }
    if let a = author, RoleIdentity.same(a, who) {
      throw UnderstudyError("rbac.author", "\(who) (\(RoleIdentity.label)) authored this change and can't approve it; two reviewers other than the author must.")
    }
    if all.contains(where: { RoleIdentity.same($0.identity, who) }) {
      throw UnderstudyError("rbac.duplicate", "\(who) (\(RoleIdentity.label)) approved this already; a second, different reviewer must approve it.")
    }
    all.append(ReviewApproval(identity: who, at: now))
    return all.count >= requiredApprovals ? .approved(all) : .pending(all, required: requiredApprovals)
  }

  /// Rejecting needs the reviewer role only.
  public static func reject(project: URL, identity: String? = nil) throws {
    try Roles.require(.reviewChanges, project: project, identity: identity)
  }

  /// "1 of 2 approvals" for the CLI, nil when nothing is recorded.
  public static func progress(_ approvals: [ReviewApproval]?) -> String? {
    guard let a = approvals, !a.isEmpty else { return nil }
    return "\(a.count) of \(requiredApprovals) approvals (\(a.map(\.identity).joined(separator: ", ")))"
  }
}
