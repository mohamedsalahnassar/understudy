// Run manifests: after a run, every file in the run folder, the playbook (and its git commit), the models used, the audit head
// and egress counts are hashed into one `RunManifest`. With a signing key the manifest becomes a `SignedDocument` and any later
// change to the evidence is detectable by `understudy verify <run dir>`. Without a key only the unsigned `manifest.json` is
// written, which proves nothing against someone who can edit both the evidence and the manifest.
import Foundation
import CryptoKit
import UnderstudyCore

public enum ManifestFiles {
  public static let unsigned = "manifest.json"
  public static let signed = "manifest.signed.json"
  public static let rerendered = "rerendered"
  /// Environment variable naming a file with a raw 32-byte Ed25519 private key.
  public static let keyVariable = "UNDERSTUDY_SIGNING_KEY"
  static func isManifest(_ relativePath: String) -> Bool { relativePath == unsigned || relativePath == signed }
}

// MARK: - Keys

public enum ManifestKeys {
  /// Raw 32 bytes, or the same bytes as hex or base64 text (so a key can be handed over in a pipeline secret).
  public static func parse(_ data: Data) -> Data? {
    if data.count == 32 { return data }
    let text = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    if text.count == 64, let h = hex(text) { return h }
    if let b = Data(base64Encoded: text), b.count == 32 { return b }
    return nil
  }
  static func hex(_ s: String) -> Data? {
    var out = Data(), it = s.makeIterator()
    while let a = it.next(), let b = it.next() { guard let v = UInt8(String([a, b]), radix: 16) else { return nil }; out.append(v) }
    return out
  }
  public static func privateKey(atPath path: String) throws -> Curve25519.Signing.PrivateKey {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    guard let data = try? Data(contentsOf: url) else { throw UnderstudyError("signing-key", "cannot read the signing key at \(path)") }
    guard let raw = parse(data), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
      throw UnderstudyError("signing-key", "\(path) is not a raw 32-byte Ed25519 private key")
    }
    return key
  }
  public static func publicKey(atPath path: String) throws -> Curve25519.Signing.PublicKey {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    guard let data = try? Data(contentsOf: url) else { throw UnderstudyError("public-key", "cannot read the public key at \(path)") }
    guard let raw = parse(data), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else {
      throw UnderstudyError("public-key", "\(path) is not a raw 32-byte Ed25519 public key")
    }
    return key
  }
  /// The key named by `UNDERSTUDY_SIGNING_KEY`, nil when the variable is unset; throws when it is set and unusable.
  public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) throws -> Curve25519.Signing.PrivateKey? {
    guard let p = env[ManifestFiles.keyVariable], !p.isEmpty else { return nil }
    return try privateKey(atPath: p)
  }
  /// Writes `<path>` (raw private key, mode 0600) and `<path>.pub` (base64 public key). Refuses to overwrite.
  @discardableResult
  public static func generate(at path: String) throws -> Curve25519.Signing.PublicKey {
    let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    guard !FileManager.default.fileExists(atPath: url.path) else { throw UnderstudyError("signing-key", "\(url.path) already exists") }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let key = Curve25519.Signing.PrivateKey()
    try key.rawRepresentation.write(to: url, options: .withoutOverwriting)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    try Data((key.publicKey.rawRepresentation.base64EncodedString() + "\n").utf8).write(to: URL(fileURLWithPath: url.path + ".pub"))
    return key.publicKey
  }
}

// MARK: - Building and writing

public enum ManifestBuilder {
  /// Every regular file below `runDir`, except the manifest files and `rerendered/`. Symbolic links are not followed or listed.
  public static func hashFiles(in runDir: URL) throws -> [RunManifest.FileEntry] {
    let root = runDir.standardizedFileURL
    guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: []) else { return [] }
    var out: [RunManifest.FileEntry] = []
    for case let url as URL in walker {
      let rel = url.pathComponents.suffix(walker.level).joined(separator: "/")   // by depth: /var and /private/var spell the same folder differently
      if rel == ManifestFiles.rerendered { walker.skipDescendants(); continue }
      let v = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
      guard v.isRegularFile == true, v.isSymbolicLink != true, !ManifestFiles.isManifest(rel) else { continue }
      let data = try Data(contentsOf: url, options: .mappedIfSafe)
      out.append(RunManifest.FileEntry(path: rel, sha256: CanonicalJSON.sha256Hex(data), bytes: data.count))
    }
    return out.sorted { $0.path < $1.path }
  }

  /// The git commit of the repository holding `file` (with `+dirty` if the file itself has uncommitted changes), nil outside a repo.
  public static func gitCommit(of file: URL) -> String? {
    let dir = file.deletingLastPathComponent()
    guard let head = git(["rev-parse", "HEAD"], in: dir), head.count >= 7 else { return nil }
    let dirty = git(["status", "--porcelain", "--", file.lastPathComponent], in: dir).map { !$0.isEmpty } ?? false
    return dirty ? head + "+dirty" : head
  }
  static func git(_ args: [String], in dir: URL) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", dir.path] + args
    let out = Pipe()
    p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
  }

  /// Counts the `decision` of each line of `<runDir>/egress.jsonl`; empty when the file does not exist.
  public static func egressCounts(runDir: URL) -> [String: Int] {
    guard let text = try? String(contentsOf: runDir.appendingPathComponent("egress.jsonl"), encoding: .utf8) else { return [:] }
    var attempted = 0, blocked = 0, allowed = 0
    for line in text.split(separator: "\n") {
      guard let o = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { continue }
      attempted += 1
      switch o["decision"] as? String { case "blocked": blocked += 1; case "allowed": allowed += 1; default: break }
    }
    return ["attempted": attempted, "blocked": blocked, "allowed": allowed]
  }

  /// Models used, from the steps' `ModelUsage.provider` ("mlx:Qwen3…", "codex:gpt…", "heuristic"). Weight checksums are not
  /// computed per run (the files are gigabytes): `sha256` stays nil unless a caller knows it.
  public static func models(of result: RunResult, checksums: [String: String] = [:], versions: [String: String] = [:]) -> [RunManifest.ModelEntry] {
    var seen = Set<String>(), out: [RunManifest.ModelEntry] = []
    for step in result.scenarios.flatMap(\.steps) {
      for u in step.models {
        let parts = u.provider.split(separator: ":", maxSplits: 1).map(String.init)
        let name = parts.count > 1 ? parts[1] : u.provider
        let key = "\(u.lane.rawValue)|\(u.provider)"
        guard seen.insert(key).inserted else { continue }
        out.append(RunManifest.ModelEntry(lane: u.lane.rawValue, name: parts.count > 1 ? "\(parts[0]):\(name)" : name, version: versions[u.provider], sha256: checksums[u.provider]))
      }
    }
    return out.sorted { ($0.lane, $0.name) < ($1.lane, $1.name) }
  }

  /// Weight checksums are not computed per run (the files are gigabytes). Where `config/models.lock.json` knows the model
  /// (matched by the repository's last path part, as the provider name spells it), its recorded `model.safetensors` hash and
  /// revision are used. That is what the lock says, not a check of the installed files (`doctor --verify-models` does that).
  public static func lockedModels(near playbook: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> (sha: [String: String], revision: [String: String]) {
    var candidates: [URL] = []
    if let p = environment[RoleIdentity.envName("MODELS_LOCK")], !p.isEmpty { candidates.append(URL(fileURLWithPath: (p as NSString).expandingTildeInPath)) }
    if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent("config/models.lock.json")) }
    var dir = playbook.deletingLastPathComponent().standardizedFileURL
    while dir.path != "/" { candidates.append(dir.appendingPathComponent("config/models.lock.json")); dir = dir.deletingLastPathComponent() }
    guard let file = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }),
          let data = try? Data(contentsOf: file), let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          (root["schema"] as? String)?.hasPrefix("models-lock/") == true, let models = root["models"] as? [[String: Any]] else { return ([:], [:]) }
    var sha: [String: String] = [:], rev: [String: String] = [:]
    for m in models {
      guard let name = m["name"] as? String ?? (m["repository"] as? String)?.split(separator: "/").last.map(String.init) else { continue }
      let weights = (m["files"] as? [[String: Any]] ?? []).first { ($0["path"] as? String) == "model.safetensors" }
      if let h = weights?["sha256"] as? String { sha["mlx:" + name] = h }
      if let r = m["revision"] as? String { rev["mlx:" + name] = r }
    }
    return (sha, rev)
  }

  public static func build(runDir: URL, result: RunResult, auditHead: String?, orgPolicyHash: String? = nil, 
                           approvals: [String] = [], now: Date = Date()) throws -> RunManifest {
    let playbook = URL(fileURLWithPath: result.playbookPath)
    let locked = lockedModels(near: playbook)
    let playbookHash = (try? Data(contentsOf: playbook)).map(CanonicalJSON.sha256Hex) ?? "unavailable"
    return RunManifest(runId: result.runId, createdAt: now, engineVersion: Brand.version, playbookPath: result.playbookPath,
                       playbookSHA256: playbookHash, gitCommit: gitCommit(of: playbook), policy: result.modelPolicy,
                       orgPolicyHash: orgPolicyHash, models: models(of: result, checksums: locked.sha, versions: locked.revision), approvals: approvals.sorted(),
                       files: try hashFiles(in: runDir), auditHead: auditHead, egress: egressCounts(runDir: runDir))
  }

  /// Writes `manifest.signed.json` when there is a key, otherwise `manifest.json`; the other one is removed so exactly one exists.
  @discardableResult
  public static func write(_ manifest: RunManifest, to runDir: URL, key: Curve25519.Signing.PrivateKey?) throws -> URL {
    let e = JSONEncoder()
    e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; e.dateEncodingStrategy = .iso8601
    let target = runDir.appendingPathComponent(key == nil ? ManifestFiles.unsigned : ManifestFiles.signed)
    let other = runDir.appendingPathComponent(key == nil ? ManifestFiles.signed : ManifestFiles.unsigned)
    if let key {
      try e.encode(try SignedDocument.sign(manifest, with: key)).write(to: target, options: .atomic)
    } else {
      try e.encode(manifest).write(to: target, options: .atomic)
    }
    try? FileManager.default.removeItem(at: other)
    return target
  }
}

// MARK: - Verifying

public struct ManifestVerification: Sendable {
  public enum Signature: Equatable, Sendable {
    case valid(keyId: String)              // signed, and a trusted key you supplied verifies it
    case invalid(String)                   // signed, and it does not verify (tampered, or signed by a key you did not trust)
    case untrusted(keyId: String)          // signed, but no trusted key was supplied, so the signature was not checked
    case unsigned                          // only an unsigned manifest exists
  }
  public var manifestFound = false
  public var signature: Signature = .unsigned
  public var modified: [String] = []
  public var missing: [String] = []
  public var added: [String] = []
  /// Files under rerendered/ (reports made after sealing, the sandbox result): not covered by the manifest, listed so nobody assumes they are.
  public var outsideManifest: [String] = []
  public var auditProblems: [AuditChain.Problem] = []
  public var auditAnchorChecked = false
  public var checkedFiles = 0
  public var requireSigned = false
  public var manifest: RunManifest?

  /// What `verify` calls success: the hashes match, nothing was added, and the signature was checked and valid. An unsigned
  /// manifest or one verified without a trusted key is *not* ok when a signature is required, and is reported as unchecked.
  public var filesIntact: Bool { manifestFound && modified.isEmpty && missing.isEmpty && added.isEmpty }
  public var ok: Bool {
    guard filesIntact, auditProblems.isEmpty else { return false }
    switch signature {
    case .valid: return true
    case .invalid: return false
    case .untrusted, .unsigned: return !requireSigned
    }
  }
  public var summary: String {
    guard manifestFound else { return "no manifest in this run folder" }
    var lines: [String] = []
    switch signature {
    case .valid(let k): lines.append("signature: valid (key \(k))")
    case .invalid(let why): lines.append("signature: INVALID — \(why)")
    case .untrusted(let k): lines.append("signature: present (key \(k)) but not checked: no trusted public key was given")
    case .unsigned: lines.append("signature: none — the manifest is unsigned, so it shows what was recorded, not that it is unchanged since")
    }
    lines.append("files: \(checkedFiles) listed, \(modified.count) modified, \(missing.count) missing, \(added.count) added")
    modified.forEach { lines.append("  modified: \($0)") }
    missing.forEach { lines.append("  missing:  \($0)") }
    added.forEach { lines.append("  added:    \($0)") }
    if !outsideManifest.isEmpty { lines.append("not covered by the manifest: \(outsideManifest.count) file(s) under \(ManifestFiles.rerendered)/ (made after sealing): \(outsideManifest.joined(separator: ", "))") }
    if auditAnchorChecked { lines.append("audit log: \(auditProblems.isEmpty ? "head found in the chain, chain intact" : "PROBLEMS")") }
    auditProblems.forEach { lines.append("  \($0)") }
    return lines.joined(separator: "\n")
  }
}

public enum ManifestVerifier {
  /// `trusted` are public keys the caller chose to trust: never a key shipped beside the manifest. `auditDirectory`, when given,
  /// is checked for the manifest's `auditHead` (and the chain itself is verified).
  public static func verify(runDir: URL, trusted: [Curve25519.Signing.PublicKey] = [], requireSigned: Bool = false,
                            auditDirectory: URL? = nil) -> ManifestVerification {
    var v = ManifestVerification()
    v.requireSigned = requireSigned
    let signedURL = runDir.appendingPathComponent(ManifestFiles.signed), plainURL = runDir.appendingPathComponent(ManifestFiles.unsigned)
    let manifest: RunManifest
    if let data = try? Data(contentsOf: signedURL) {
      guard let doc = try? CanonicalJSON.decoder().decode(SignedDocument<RunManifest>.self, from: data) else {
        v.manifestFound = true; v.signature = .invalid("\(ManifestFiles.signed) cannot be read"); return v
      }
      manifest = doc.payload
      if trusted.isEmpty { v.signature = .untrusted(keyId: doc.keyId) }
      else if doc.verify(trusted: trusted) { v.signature = .valid(keyId: doc.keyId) }
      else { v.signature = .invalid("not signed by any trusted key, or the manifest was changed") }
    } else if let data = try? Data(contentsOf: plainURL), let m = try? CanonicalJSON.decoder().decode(RunManifest.self, from: data) {
      manifest = m; v.signature = .unsigned
    } else { return v }
    v.manifestFound = true
    v.manifest = manifest

    let listed = Dictionary(manifest.files.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    let actual = (try? ManifestBuilder.hashFiles(in: runDir)) ?? []
    let now = Dictionary(actual.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    v.checkedFiles = listed.count
    for (path, entry) in listed.sorted(by: { $0.key < $1.key }) {
      guard let a = now[path] else { v.missing.append(path); continue }
      if a.sha256 != entry.sha256 { v.modified.append(path) }
    }
    v.added = now.keys.filter { listed[$0] == nil }.sorted()
    let re = runDir.appendingPathComponent(ManifestFiles.rerendered)
    if let it = FileManager.default.enumerator(at: re, includingPropertiesForKeys: [.isRegularFileKey]) {
      for case let u as URL in it where (try? u.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
        v.outsideManifest.append(ManifestFiles.rerendered + "/" + u.pathComponents.suffix(it.level).joined(separator: "/"))
      }
      v.outsideManifest.sort()
    }

    if let auditDirectory, let head = manifest.auditHead, FileManager.default.fileExists(atPath: auditDirectory.appendingPathComponent("audit.jsonl").path) {
      v.auditAnchorChecked = true
      if let r = try? AuditChain(directory: auditDirectory).verify(anchors: [.init(hash: head, source: "the manifest of \(manifest.runId)")]) { v.auditProblems = r.problems }
      else { v.auditProblems = [.init(kind: .unreadable, line: nil, message: "the audit log cannot be read")] }
    }
    return v
  }
}

// MARK: - Re-rendering a sealed run

public enum RunEvidence {
  /// Where a re-render of a run's reports goes. A run with a manifest is sealed: its files stay as they are, so verification
  /// keeps passing, and the new reports go to `<run dir>/rerendered/` (where screenshots resolve through a `steps` link to the
  /// originals). A run without a manifest is re-rendered in place, as before.
  public static func hasManifest(_ runDir: URL) -> Bool {
    let fm = FileManager.default
    return fm.fileExists(atPath: runDir.appendingPathComponent(ManifestFiles.signed).path)
      || fm.fileExists(atPath: runDir.appendingPathComponent(ManifestFiles.unsigned).path)
  }

  public static func reportDirectory(for runDir: URL) -> URL {
    let fm = FileManager.default
    guard hasManifest(runDir) else { return runDir }
    let out = runDir.appendingPathComponent(ManifestFiles.rerendered, isDirectory: true)
    try? fm.createDirectory(at: out, withIntermediateDirectories: true)
    for shared in ["steps", "screenshots"] where fm.fileExists(atPath: runDir.appendingPathComponent(shared).path) {
      let link = out.appendingPathComponent(shared)
      if (try? fm.destinationOfSymbolicLink(atPath: link.path)) == nil, !fm.fileExists(atPath: link.path) {
        try? fm.createSymbolicLink(atPath: link.path, withDestinationPath: "../" + shared)
      }
    }
    return out
  }

  public static func isSealed(_ runDir: URL) -> Bool { hasManifest(runDir) }
}
