// Shared types of the organisation controls: signing, policy lock, audit log, run manifests.
// Nothing here is active unless an org policy or a signing key is present: with neither, the product behaves as before.
import Foundation
import CryptoKit
import UnderstudyCore

// MARK: - Canonical JSON and signing

public enum CanonicalJSON {
  /// Sorted keys, no extra whitespace, ISO-8601 dates: the bytes that get hashed and signed.
  public static func encode<T: Encodable>(_ value: T) throws -> Data {
    let e = JSONEncoder()
    e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    e.dateEncodingStrategy = .iso8601
    return try e.encode(value)
  }
  public static func decoder() -> JSONDecoder {
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
  }
  public static func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
}

/// A payload with a detached Ed25519 signature over its canonical JSON. Used for org policies and run manifests.
public struct SignedDocument<Payload: Codable & Sendable>: Codable, Sendable {
  public var payload: Payload
  public var keyId: String                 // first 16 hex chars of the SHA-256 of the raw public key
  public var signature: String             // base64 Ed25519 signature over CanonicalJSON.encode(payload)
  public init(payload: Payload, keyId: String, signature: String) { self.payload = payload; self.keyId = keyId; self.signature = signature }

  public static func sign(_ payload: Payload, with key: Curve25519.Signing.PrivateKey) throws -> SignedDocument {
    let sig = try key.signature(for: CanonicalJSON.encode(payload))
    return SignedDocument(payload: payload, keyId: Signing.keyId(key.publicKey), signature: sig.base64EncodedString())
  }
  /// True only if the signature verifies with one of `trusted` and the key id matches it.
  public func verify(trusted: [Curve25519.Signing.PublicKey]) -> Bool {
    guard let sig = Data(base64Encoded: signature), let bytes = try? CanonicalJSON.encode(payload) else { return false }
    return trusted.contains { Signing.keyId($0) == keyId && $0.isValidSignature(sig, for: bytes) }
  }
}

public enum Signing {
  public static func keyId(_ key: Curve25519.Signing.PublicKey) -> String { String(CanonicalJSON.sha256Hex(key.rawRepresentation).prefix(16)) }
  public static func publicKey(base64: String) -> Curve25519.Signing.PublicKey? {
    Data(base64Encoded: base64).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }
  }
}

// MARK: - Org policy lock

/// Signed by the organisation, delivered by MDM (managed preferences) or a file. When present and valid it overrides
/// `--policy`, MCP arguments, and every egress-capable option; when its signature fails, runs refuse to start.
public struct OrgPolicy: Codable, Hashable, Sendable {
  public var version: Int
  public var organisation: String
  public var issuedAt: Date
  public var modelPolicy: String           // offline, local, frontier, auto: the most permissive policy any run may use
  public var approvedProviders: [String]   // model providers allowed when modelPolicy permits cloud, e.g. "codex", "claude"
  public var egressAllow: [String]         // host globs or "loopback"; everything else is refused and recorded
  public var denyActions: [String]         // extra forbidden-action patterns, merged into the action guard
  public var requireSignedManifests: Bool
  public var requireTwoPersonForAssertions: Bool
  public var allowRemoteSync: Bool         // memory sync / review export to non-local remotes
  public init(version: Int = 1, organisation: String, issuedAt: Date, modelPolicy: String = "local", approvedProviders: [String] = [],
              egressAllow: [String] = ["loopback"], denyActions: [String] = [], requireSignedManifests: Bool = true,
              requireTwoPersonForAssertions: Bool = true, allowRemoteSync: Bool = false) {
    self.version = version; self.organisation = organisation; self.issuedAt = issuedAt; self.modelPolicy = modelPolicy
    self.approvedProviders = approvedProviders; self.egressAllow = egressAllow; self.denyActions = denyActions
    self.requireSignedManifests = requireSignedManifests; self.requireTwoPersonForAssertions = requireTwoPersonForAssertions
    self.allowRemoteSync = allowRemoteSync
  }
}

/// One attempt to reach the network or start an egress-capable child process, by the engine or its children
/// (not the app under test). Written to `<run dir>/egress.jsonl`.
public struct EgressRecord: Codable, Sendable {
  public enum Channel: String, Codable, Sendable { case http, process, mcp, otlp, git, modelDownload }
  public enum Decision: String, Codable, Sendable { case allowed, blocked }
  public var at: Date
  public var channel: Channel
  public var destination: String           // host, URL without query, or executable name
  public var decision: Decision
  public var reason: String
  public var component: String             // e.g. "ModelKit.CodexCLIProvider", "ToolKit.OpenAPIAdapter"
  public init(at: Date, channel: Channel, destination: String, decision: Decision, reason: String, component: String) {
    self.at = at; self.channel = channel; self.destination = destination; self.decision = decision; self.reason = reason; self.component = component
  }
}

/// The single question every egress-capable component asks before it connects or spawns.
public protocol EgressGate: Sendable {
  func check(channel: EgressRecord.Channel, destination: String, component: String) -> EgressRecord
}

// MARK: - Audit chain and run manifest

public struct AuditRecord: Codable, Sendable {
  public var seq: Int
  public var at: Date
  public var kind: String                  // run.start, run.end, tool.call, guard, egress, approval, policy, manifest
  public var actor: String                 // recorded identity (self-asserted unless SSO exists)
  public var subject: String               // run id, proposal id, playbook path…
  public var detail: [String: String]      // redacted; never secrets or typed text
  public var prevHash: String              // hash of the previous record, or 64 zeros for the first
  public var hash: String                  // sha256 of the canonical JSON of this record with `hash` empty
  public init(seq: Int, at: Date, kind: String, actor: String, subject: String, detail: [String: String], prevHash: String, hash: String = "") {
    self.seq = seq; self.at = at; self.kind = kind; self.actor = actor; self.subject = subject; self.detail = detail
    self.prevHash = prevHash; self.hash = hash
  }
}

public struct RunManifest: Codable, Sendable {
  public struct FileEntry: Codable, Hashable, Sendable {
    public var path: String                // relative to the run directory
    public var sha256: String
    public var bytes: Int
    public init(path: String, sha256: String, bytes: Int) { self.path = path; self.sha256 = sha256; self.bytes = bytes }
  }
  public struct ModelEntry: Codable, Hashable, Sendable {
    public var lane: String
    public var name: String
    public var version: String?
    public var sha256: String?
    public init(lane: String, name: String, version: String? = nil, sha256: String? = nil) { self.lane = lane; self.name = name; self.version = version; self.sha256 = sha256 }
  }
  public var runId: String
  public var createdAt: Date
  public var engineVersion: String
  public var playbookPath: String
  public var playbookSHA256: String
  public var gitCommit: String?
  public var policy: String                // effective model policy
  public var orgPolicyHash: String?
  public var models: [ModelEntry]
  public var approvals: [String]           // proposal or candidate ids accepted that this run's playbook depends on
  public var files: [FileEntry]
  public var auditHead: String?            // hash of the last audit record written for this run (anchors truncation)
  public var egress: [String: Int]         // "attempted", "blocked", "allowed"
  public init(runId: String, createdAt: Date, engineVersion: String, playbookPath: String, playbookSHA256: String, gitCommit: String? = nil,
              policy: String, orgPolicyHash: String? = nil, models: [ModelEntry] = [], approvals: [String] = [],
              files: [FileEntry] = [], auditHead: String? = nil, egress: [String: Int] = [:]) {
    self.runId = runId; self.createdAt = createdAt; self.engineVersion = engineVersion; self.playbookPath = playbookPath
    self.playbookSHA256 = playbookSHA256; self.gitCommit = gitCommit; self.policy = policy; self.orgPolicyHash = orgPolicyHash
    self.models = models; self.approvals = approvals; self.files = files; self.auditHead = auditHead; self.egress = egress
  }
}

// MARK: - Roles

public enum Role: String, Codable, Sendable, CaseIterable { case author, reviewer, runner, auditor, admin }

public struct RoleAssignment: Codable, Hashable, Sendable {
  public var identity: String              // e.g. git email or macOS user; self-asserted without SSO
  public var roles: [Role]
  public init(identity: String, roles: [Role]) { self.identity = identity; self.roles = roles }
}
