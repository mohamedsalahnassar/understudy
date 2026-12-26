// `policy show | verify | check | keygen | sign` and `attest <run dir>`: the organisation's signed policy lock
// and the egress attestation of a run.
import ArgumentParser
import CryptoKit
import Engine
import Foundation
import GovernanceKit
import UnderstudyCore

struct PolicyCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "policy", abstract: "The organisation's signed policy lock: what it allows, whether it verifies, and the tools to make one.",
    discussion: "Looked for in managed preferences (/Library/Managed Preferences/\(Brand.bundleIdentifier).plist, key \(OrgPolicyLoader.managedKey)), then \(OrgPolicyLoader.policyEnv)=<file>, then ~/Library/Application Support/\(Brand.supportDirName)/org-policy.json. Trusted public keys: \(OrgPolicyLoader.keysEnv) or \(OrgPolicyLoader.keysFolder)/ next to the file. No policy: nothing is locked. A policy that does not verify refuses every run (exit 2).",
    subcommands: [Show.self, Verify.self, Check.self, Keygen.self, Sign.self])

  static func describe(_ load: OrgPolicyLoad) -> [String] {
    switch load {
    case .absent: return ["no org policy: nothing is locked"]
    case let .invalid(source, reason): return ["INVALID org policy at \(source): \(reason)", "every run is refused until it is fixed or removed"]
    case let .locked(l):
      let p = l.policy
      return ["org policy of \(p.organisation), version \(p.version), issued \(ISO8601DateFormatter().string(from: p.issuedAt))",
              "source:            \(l.source)",
              "signature:         verified (key id \(l.document.keyId))",
              "hash:              \(l.hash)",
              "model policy cap:  \(p.modelPolicy)",
              "approved providers: \(p.approvedProviders.isEmpty ? "none" : p.approvedProviders.joined(separator: ", "))",
              "egress allowed:    \(p.egressAllow.isEmpty ? "nothing" : p.egressAllow.joined(separator: ", "))",
              "denied actions:    \(p.denyActions.isEmpty ? "none extra" : p.denyActions.joined(separator: ", "))",
              "remote sync / PRs: \(p.allowRemoteSync ? "allowed" : "refused")",
              "signed manifests:  \(p.requireSignedManifests ? "required" : "optional")",
              "two-person review: \(p.requireTwoPersonForAssertions ? "required for assertion changes" : "not required")"]
    }
  }

  struct Show: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print the policy in force and where it came from.")
    @Flag(help: "Print the signed document as JSON.") var json = false
    func run() async throws {
      let load = PolicyContext.current
      if json, let l = load.lock {
        say(String(decoding: try CanonicalJSON.encode(l.document), as: UTF8.self))
      } else { PolicyCommand.describe(load).forEach(say) }
      if case .invalid = load { throw ExitCode(2) }
    }
  }

  struct Verify: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Check a policy's signature and fields. Exit 0 valid (or no policy), 2 invalid.")
    @Option(help: "A policy file to check instead of the one in force.") var file: String?
    @Option(help: "Trusted public key file or folder (default: \(OrgPolicyLoader.keysEnv), else \(OrgPolicyLoader.keysFolder)/ next to the file).") var keys: String?
    func run() async throws {
      let load: OrgPolicyLoad
      if let file {
        let url = absolute(file)
        guard let data = try? Data(contentsOf: url) else { throw UnderstudyError("org-policy", "cannot read \(url.path)") }
        let trusted = keys.map { OrgPolicyLoader.readKeys(absolute($0)) } ?? OrgPolicyLoader.keys(for: url, environment: ProcessInfo.processInfo.environment)
        load = OrgPolicyLoader.verify(data, keys: trusted, source: url.path)
      } else { load = PolicyContext.current }
      PolicyCommand.describe(load).forEach(say)
      if case .invalid = load { throw ExitCode(2) }
    }
  }

  struct Check: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Ask the egress gate about one destination without connecting. Exit 0 allowed (or no policy), 1 blocked, 2 invalid policy.",
      discussion: "Channels: http, otlp, modelDownload (a URL or host), process, mcp (an executable name), git (a remote). scripts/setup-models.sh asks `check modelDownload huggingface.co` before it downloads.")
    @Argument(help: "http, otlp, modelDownload, process, mcp or git.") var channel: String
    @Argument(help: "URL, host, executable or remote.") var destination: String
    func run() async throws {
      guard let ch = EgressRecord.Channel(rawValue: channel) else { throw ValidationError("unknown channel \(channel)") }
      let load = PolicyContext.current
      guard let gate = load.gate else { say("allowed: no org policy"); return }
      let r = gate.decide(channel: ch, destination: destination, component: "cli")
      say("\(r.decision.rawValue): \(r.reason)")
      if case .invalid = load { throw ExitCode(2) }
      if r.decision == .blocked { throw ExitCode(1) }
    }
  }

  struct Keygen: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Make an Ed25519 key pair for signing policies: <id>.key (private, mode 600) and <id>.pub.")
    @Option(help: "Folder to write into.") var out: String
    func run() async throws {
      let dir = absolute(out)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      let key = Curve25519.Signing.PrivateKey()
      let id = Signing.keyId(key.publicKey)
      let priv = dir.appendingPathComponent("\(id).key"), pub = dir.appendingPathComponent("\(id).pub")
      guard FileManager.default.createFile(atPath: priv.path, contents: Data(key.rawRepresentation.base64EncodedString().utf8), attributes: [.posixPermissions: 0o600]) else {
        throw UnderstudyError("org-policy", "cannot write \(priv.path)")
      }
      try Data((key.publicKey.rawRepresentation.base64EncodedString() + "\n").utf8).write(to: pub)
      say(pub.path)
      warn("private key: \(priv.path). Keep it off this Mac's runners and out of git; distribute only the .pub file.")
    }
  }

  struct Sign: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Sign an org policy (JSON of the OrgPolicy fields) with a private key from `policy keygen`.")
    @Option(help: "Private key file (<id>.key).") var key: String
    @Option(help: "Policy JSON: version, organisation, issuedAt (ISO-8601), modelPolicy, approvedProviders, egressAllow, denyActions, requireSignedManifests, requireTwoPersonForAssertions, allowRemoteSync.") var payload: String
    @Option(help: "Where to write the signed policy.") var out: String
    func run() async throws {
      let keyText = try read(key).trimmingCharacters(in: .whitespacesAndNewlines)
      guard let raw = Data(base64Encoded: keyText), let k = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
        throw UnderstudyError("org-policy", "\(key) is not a private key written by `policy keygen`")
      }
      let p: OrgPolicy
      do { p = try CanonicalJSON.decoder().decode(OrgPolicy.self, from: Data(try read(payload).utf8)) } catch {
        throw UnderstudyError("org-policy", "\(payload) is not an org policy: \(error)")
      }
      if let why = OrgPolicyLoader.problem(p) { throw UnderstudyError("org-policy", why) }
      try CanonicalJSON.encode(try SignedDocument.sign(p, with: k)).write(to: absolute(out), options: .atomic)
      say(absolute(out).path)
    }
  }
}

struct AttestCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "attest", abstract: "Write egress-attestation.json (in <run dir>/rerendered/ when the run is sealed): what the run tried to reach, the policy, and the sandbox result if any.")
  @Argument(help: "Run folder.") var runDir: String
  func run() async throws {
    let dir = absolute(runDir)
    let r = try EngineJSON.loadResult(runDir: dir)
    // A sealed run (manifest.json) keeps verifying: the attestation goes to <run dir>/rerendered/, like re-rendered reports.
    // (A run under an org policy already has one inside its manifest, written before sealing; this one adds the sandbox result.)
    let outDir = RunEvidence.reportDirectory(for: dir)
    let a = EgressAttestation.build(for: r, runDir: dir, sandboxFolders: [outDir, dir])
    let org = a.orgPolicy, sandbox = a.sandbox
    let out = try a.write(to: outDir)
    say(out.path)
    say("egress: \(a.egress["attempted"] ?? 0) attempted, \(a.egress["blocked"] ?? 0) blocked, \(a.egress["allowed"] ?? 0) allowed; policy \(r.modelPolicy)"
        + (org.map { ", org policy \($0.organisation) \($0.hash.prefix(12))" } ?? ", no org policy")
        + (sandbox.map { ", sandbox \($0.tool ?? "?"): \($0.deniedOutbound.map { "\($0) denied" } ?? "no deny count")" } ?? ", not sandboxed"))
  }
}

/// Early, clear refusals in the CLI process. The engine enforces the same rules itself (`RunSession`).
enum PolicyCLI {
  /// Throws for an invalid policy; warns when a requested model policy will be lowered.
  static func preflight(requested: ModelPolicy) throws {
    let (p, note) = try PolicyContext.cap(requested)
    if let note, p != requested { warn("warning: \(note)") }
  }
  /// Commands outside a run (memory sync, review export, tools) write their egress records to `<work dir>/egress.jsonl`.
  static func attachLog(workDir: URL) {
    guard let gate = PolicyContext.gate, gate.log.file == nil else { return }
    gate.log.attach(workDir.appendingPathComponent("egress.jsonl"))
  }
}
