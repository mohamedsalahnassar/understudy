// Org policy lock: a `SignedDocument<OrgPolicy>` delivered by MDM or a file caps what any run may do.
// With no policy anywhere nothing changes. A policy that is present but cannot be trusted refuses every run (fail closed).
import CryptoKit
import Foundation
import UnderstudyCore

// MARK: - Model policy tiers

public enum ModelTier {
  /// offline 0 < local 1 < frontier = auto 2. frontier and auto both may send data to a cloud provider, so they are one tier.
  public static func rank(_ p: ModelPolicy) -> Int {
    switch p { case .offline: return 0; case .local: return 1; case .frontier, .auto: return 2 }
  }
  public static func rank(_ s: String) -> Int? { ModelPolicy(rawValue: s).map(rank) }
}

// MARK: - A loaded, trusted policy

public final class OrgPolicyLock: @unchecked Sendable {
  public let document: SignedDocument<OrgPolicy>
  public let source: String               // where it was found: a file path or "managed preferences <path>"
  public let hash: String                 // sha256 of the canonical JSON of the signed document
  public let gate: PolicyEgressGate
  public var policy: OrgPolicy { document.payload }
  public var cap: ModelPolicy { ModelPolicy(rawValue: policy.modelPolicy) ?? .offline }

  public init(document: SignedDocument<OrgPolicy>, source: String) {
    self.document = document; self.source = source
    self.hash = (try? CanonicalJSON.sha256Hex(CanonicalJSON.encode(document))) ?? ""
    self.gate = PolicyEgressGate(policy: document.payload)
  }

  /// The requested policy if it is as strict as the cap or stricter, else the cap. Equal tiers keep the request
  /// (a cap of frontier allows auto and the other way round).
  public func clamp(_ requested: ModelPolicy) -> ModelPolicy {
    ModelTier.rank(requested) <= ModelTier.rank(cap) ? requested : cap
  }

  /// Whether a cloud model provider ("codex", "claude") may be used at all under this lock.
  public func providerApproved(_ name: String) -> Bool {
    ModelTier.rank(cap) >= 2 && policy.approvedProviders.contains { $0.lowercased() == name.lowercased() }
  }
}

/// What was found: nothing, a policy that verified, or one that is present but not trusted.
public enum OrgPolicyLoad: Sendable {
  case absent
  case locked(OrgPolicyLock)
  case invalid(source: String, reason: String)

  public var lock: OrgPolicyLock? { if case let .locked(l) = self { return l }; return nil }

  /// The gate every egress-capable component consults: nil when there is no policy (today's behaviour);
  /// a gate that refuses everything when the policy is invalid.
  public var gate: PolicyEgressGate? {
    switch self {
    case .absent: return nil
    case let .locked(l): return l.gate
    case let .invalid(source, reason): return PolicyEgressGate.closed(reason: "the org policy at \(source) is invalid: \(reason)")
    }
  }
}

// MARK: - Where policies come from

public enum OrgPolicyLoader {
  /// `UNDERSTUDY_ORG_POLICY` and `UNDERSTUDY_ORG_POLICY_KEYS`, renamed with the brand.
  public static func envName(_ suffix: String) -> String {
    Brand.cliName.uppercased().replacingOccurrences(of: "-", with: "_") + "_" + suffix
  }
  public static var policyEnv: String { envName("ORG_POLICY") }
  public static var keysEnv: String { envName("ORG_POLICY_KEYS") }
  public static let managedKey = "OrgPolicy"            // JSON text (or data) of the signed document
  public static let managedKeysKey = "OrgPolicyKeys"    // array of base64 raw Ed25519 public keys
  public static let keysFolder = "org-policy-keys"

  public struct Locations: Sendable {
    public var managedPlists: [URL]
    public var userFile: URL
    public var environment: [String: String]
    public init(managedPlists: [URL], userFile: URL, environment: [String: String]) {
      self.managedPlists = managedPlists; self.userFile = userFile; self.environment = environment
    }
    public static var standard: Locations {
      let managed = URL(fileURLWithPath: "/Library/Managed Preferences")
      return Locations(
        managedPlists: [managed.appendingPathComponent(NSUserName()).appendingPathComponent("\(Brand.bundleIdentifier).plist"),
                        managed.appendingPathComponent("\(Brand.bundleIdentifier).plist")],
        userFile: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
          .appendingPathComponent(Brand.supportDirName).appendingPathComponent("org-policy.json"),
        environment: ProcessInfo.processInfo.environment)
    }
  }

  /// Loaded once per process from the standard places. A valid policy also feeds the run manifest: its hash
  /// and `requireSignedManifests`. Without one the manifest hooks keep their defaults (and whatever tests set).
  public static let process: OrgPolicyLoad = {
    let l = load(.standard)
    if l.lock != nil {
      RunEvidence.orgPolicyHash = { PolicyContext.lock?.hash }
      RunEvidence.requireSigned = { PolicyContext.lock?.policy.requireSignedManifests ?? false }
    }
    return l
  }()

  /// Managed preferences win over everything: when MDM delivers a policy, the environment variable and the user file
  /// are ignored. Then the environment variable, then the user file.
  public static func load(_ loc: Locations) -> OrgPolicyLoad {
    let fm = FileManager.default
    for plist in loc.managedPlists where fm.fileExists(atPath: plist.path) {
      let source = "managed preferences \(plist.path)"
      guard let d = try? Data(contentsOf: plist),
            let dict = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any] else {
        return .invalid(source: source, reason: "the plist cannot be read")
      }
      guard let value = dict[managedKey] else { continue }       // a plist without the key: other settings only
      let json: Data? = (value as? Data) ?? (value as? String).map { Data($0.utf8) }
      guard let json else { return .invalid(source: source, reason: "\(managedKey) is neither a string nor data") }
      let keys = (dict[managedKeysKey] as? [String] ?? []).compactMap(Signing.publicKey(base64:))
      return verify(json, keys: keys, source: source)
    }
    if let path = loc.environment[policyEnv], !path.isEmpty {
      let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
      guard let json = try? Data(contentsOf: url) else { return .invalid(source: url.path, reason: "\(policyEnv) is set but the file cannot be read") }
      return verify(json, keys: keys(for: url, environment: loc.environment), source: url.path)
    }
    if fm.fileExists(atPath: loc.userFile.path) {
      guard let json = try? Data(contentsOf: loc.userFile) else { return .invalid(source: loc.userFile.path, reason: "the file cannot be read") }
      return verify(json, keys: keys(for: loc.userFile, environment: loc.environment), source: loc.userFile.path)
    }
    return .absent
  }

  /// `UNDERSTUDY_ORG_POLICY_KEYS` (a folder or one file), else `org-policy-keys/` next to the policy file.
  /// A key file holds the base64 of the raw 32-byte Ed25519 public key (`policy keygen` writes `<id>.pub`).
  public static func keys(for policyFile: URL, environment: [String: String]) -> [Curve25519.Signing.PublicKey] {
    let place = environment[keysEnv].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
      ?? policyFile.deletingLastPathComponent().appendingPathComponent(keysFolder)
    return readKeys(place)
  }

  public static func readKeys(_ place: URL) -> [Curve25519.Signing.PublicKey] {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: place.path, isDirectory: &isDir) else { return [] }
    let files = isDir.boolValue
      ? ((try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "pub" }
      : [place]
    return files.sorted { $0.path < $1.path }.compactMap { f in
      (try? String(contentsOf: f, encoding: .utf8)).flatMap { Signing.publicKey(base64: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }
  }

  /// Decodes, checks the signature against `keys` and checks the fields. Any failure is `.invalid`.
  public static func verify(_ json: Data, keys: [Curve25519.Signing.PublicKey], source: String) -> OrgPolicyLoad {
    let doc: SignedDocument<OrgPolicy>
    do { doc = try CanonicalJSON.decoder().decode(SignedDocument<OrgPolicy>.self, from: json) } catch {
      return .invalid(source: source, reason: "not a signed org policy: \(error)")
    }
    guard !keys.isEmpty else { return .invalid(source: source, reason: "no trusted public key found (\(keysEnv) or \(keysFolder)/ next to the policy)") }
    guard doc.verify(trusted: keys) else { return .invalid(source: source, reason: "the signature does not verify with any trusted key (key id \(doc.keyId))") }
    if let why = problem(doc.payload) { return .invalid(source: source, reason: why) }
    return .locked(OrgPolicyLock(document: doc, source: source))
  }

  /// Field checks that a signature cannot make safe.
  public static func problem(_ p: OrgPolicy) -> String? {
    guard p.version == 1 else { return "version \(p.version) is not supported (this release reads version 1)" }
    guard ModelPolicy(rawValue: p.modelPolicy) != nil else {
      return "modelPolicy \"\(p.modelPolicy)\" is not one of \(ModelPolicy.allCases.map(\.rawValue).joined(separator: ", "))"
    }
    if let bad = p.egressAllow.first(where: { $0.trimmingCharacters(in: .whitespaces).isEmpty }) { return "egressAllow has an empty entry \"\(bad)\"" }
    return nil
  }
}

// MARK: - The policy in force

/// The policy every component consults. Tests scope their own with `PolicyContext.$scoped.withValue(...)`; they never
/// touch the process-wide one, the environment or the real policy locations.
public enum PolicyContext {
  @TaskLocal public static var scoped: OrgPolicyLoad?
  public static var current: OrgPolicyLoad { scoped ?? OrgPolicyLoader.process }
  public static var lock: OrgPolicyLock? { current.lock }
  public static var gate: PolicyEgressGate? { current.gate }

  /// Refuses with a clear error when the policy is present but invalid. Returns the lock (nil when there is none).
  @discardableResult
  public static func requireValid() throws -> OrgPolicyLock? {
    if case let .invalid(source, reason) = current {
      throw UnderstudyError("org-policy", "refusing to run: the org policy at \(source) is invalid: \(reason). Fix or remove it (`\(Brand.cliName) policy verify`)")
    }
    return current.lock
  }

  /// Caps a requested model policy. Returns the policy to use and, when it was lowered, a note saying so.
  public static func cap(_ requested: ModelPolicy) throws -> (policy: ModelPolicy, note: String?) {
    guard let lock = try requireValid() else { return (requested, nil) }
    let p = lock.clamp(requested)
    return (p, p == requested ? nil
            : "the org policy of \(lock.policy.organisation) caps the model policy at \(lock.cap.rawValue): \(requested.rawValue) was lowered to \(p.rawValue)")
  }

  /// Extra forbidden-action patterns from the org policy, for the action guard (deny).
  public static var denyActions: [String] { lock?.policy.denyActions ?? [] }
}
