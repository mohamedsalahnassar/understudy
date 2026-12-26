// `audit init | verify | export | keygen` and `verify <run dir>`: the hash-chained audit log and signed run manifests.
// Identities in the log are recorded (git email, macOS user), never authenticated: there is no single sign-on in this build.
import ArgumentParser
import CryptoKit
import Foundation
import GovernanceKit
import UnderstudyCore

extension AuditExport.Format: ExpressibleByArgument {}

extension ProjectOptions {
  var auditDirectory: URL { root.appendingPathComponent(Brand.workDirName).appendingPathComponent("audit", isDirectory: true) }
}

struct AuditCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "audit", abstract: "The tamper-evident audit log and signing keys.",
    subcommands: [Initialise.self, Verify.self, Export.self, Keygen.self])

  struct Initialise: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "init", abstract: "Start the audit log in this project (runs and approvals are recorded from then on).")
    @OptionGroup var project: ProjectOptions
    func run() async throws {
      let chain = AuditChain(directory: project.auditDirectory)
      if let head = try chain.head() { say("audit log already exists: \(chain.file.path) (head \(head.prefix(12))…)"); return }
      let r = try chain.append(kind: "policy", actor: Identity.recorded(near: project.root).name, subject: "audit",
                               detail: ["event": "audit-enabled", "identity": "self-asserted"])
      say("started \(chain.file.path) (first record \(r.hash.prefix(12))…)")
    }
  }

  struct Verify: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Check the chain: edited, deleted and reordered records, and, through run manifests, a cut-off tail.",
      discussion: "Exit code 1 when anything is wrong. The chain on its own cannot show that records were cut off its end; every run manifest in the project that names an audit head is used as an anchor. A chain whose writer could also rewrite the manifests could be replaced wholesale: sign manifests (UNDERSTUDY_SIGNING_KEY) and verify them with `\(Brand.cliName) verify`.")
    @OptionGroup var project: ProjectOptions
    func run() async throws {
      let chain = AuditChain(directory: project.auditDirectory)
      guard FileManager.default.fileExists(atPath: chain.file.path) else { throw ValidationError("no audit log at \(chain.file.path); `\(Brand.cliName) audit init` starts one") }
      var anchors: [AuditChain.Anchor] = []
      let runs = (try? FileManager.default.contentsOfDirectory(at: project.runs, includingPropertiesForKeys: nil)) ?? []
      for dir in runs.sorted(by: { $0.path < $1.path }) {
        if let m = ManifestVerifier.verify(runDir: dir).manifest, let head = m.auditHead {
          let name = FileManager.default.fileExists(atPath: dir.appendingPathComponent(ManifestFiles.signed).path) ? ManifestFiles.signed : ManifestFiles.unsigned
          anchors.append(.init(hash: head, source: "\(dir.lastPathComponent)/\(name)"))
        }
      }
      let v = try chain.verify(anchors: anchors)
      say("\(v.records) records, \(v.anchorsChecked) manifest anchor(s) checked" + (v.head.map { ", head \($0.prefix(12))…" } ?? ""))
      if v.ok { say("audit log: chain intact"); return }
      v.problems.forEach { say("  \($0)") }
      say("audit log: PROBLEMS FOUND")
      throw ExitCode(1)
    }
  }

  struct Export: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Print the log for a SIEM: JSON lines, or ArcSight CEF.")
    @OptionGroup var project: ProjectOptions
    @Option(help: "jsonl or cef.") var format: AuditExport.Format = .jsonl
    @Option(help: "Only records at or after this time (2026-12-01 or 2026-12-01T09:00:00Z).") var since: String?
    func run() async throws {
      var cutoff: Date?
      if let since {
        guard let d = AuditExport.parseSince(since) else { throw ValidationError("--since: expected 2026-12-01 or 2026-12-01T09:00:00Z, got \(since)") }
        cutoff = d
      }
      let chain = AuditChain(directory: project.auditDirectory)
      guard FileManager.default.fileExists(atPath: chain.file.path) else { throw ValidationError("no audit log at \(chain.file.path)") }
      FileHandle.standardOutput.write(Data(try AuditExport.render(try chain.records(), format: format, since: cutoff).utf8))
    }
  }

  struct Keygen: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
      abstract: "Make an Ed25519 signing key for run manifests.",
      discussion: "Writes the raw private key to <path> (mode 0600) and the public key (base64) to <path>.pub. Point \(ManifestFiles.keyVariable) at the private file; give the .pub to whoever verifies. Keep the private key out of the repository.")
    @Argument(help: "Where to write the private key.") var path: String
    func run() async throws {
      let pub = try ManifestKeys.generate(at: path)
      say("private key: \(absolute(path).path)\npublic key:  \(absolute(path).path).pub  (key id \(Signing.keyId(pub)))")
    }
  }
}

struct VerifyCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "verify", abstract: "Check a run folder against its manifest: signature and every file hash.",
    discussion: "Exit code 0 only when every file matches, nothing was added, and the signature was checked against a key you trust. A manifest without a signature, or a signature with no --public-key to check it, is reported as such and passes only without --require-signed.")
  @Argument(help: "Run folder.") var runDir: String
  @Option(name: .customLong("public-key"), help: ArgumentHelp("Trusted public key file (raw, hex or base64). Repeatable.", valueName: "file")) var publicKeys: [String] = []
  @Flag(help: "Fail unless the manifest is signed and the signature verifies.") var requireSigned = false
  @Option(help: ArgumentHelp("Audit folder to check the manifest's head against (default: <project>/\(Brand.workDirName)/audit next to the runs).", valueName: "dir")) var audit: String?

  func run() async throws {
    let dir = absolute(runDir)
    var trusted = try publicKeys.map { try ManifestKeys.publicKey(atPath: $0) }
    // The signer's own key counts as trusted on the machine that holds it.
    if trusted.isEmpty, let k = try? ManifestKeys.fromEnvironment() { trusted = [k.publicKey] }
    let auditDir = audit.map(absolute) ?? AuditChain.directory(besideRunsAt: dir.deletingLastPathComponent())
    let v = ManifestVerifier.verify(runDir: dir, trusted: trusted, requireSigned: requireSigned, auditDirectory: auditDir)
    say(v.summary)
    if v.ok {
      switch v.signature {
      case .valid: say("verified")
      case .untrusted: say("hashes match; the signature was not checked (pass --public-key)")
      default: say("hashes match; the manifest is unsigned, so this is not proof")
      }
    } else if v.manifestFound { say("NOT VERIFIED") }
    if !v.ok { throw ExitCode(1) }
  }
}
