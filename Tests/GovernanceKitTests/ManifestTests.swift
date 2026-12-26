import Testing
import Foundation
import CryptoKit
import UnderstudyCore
@testable import GovernanceKit

/// A run folder under `<project>/.understudy/runs/<id>` with a few evidence files and a matching RunResult.
private struct Fixture {
  let project: URL, outputRoot: URL, runDir: URL, result: RunResult, playbook: URL
  init(runId: String = "20261222-090000-demo") throws {
    project = auditScratchDir("manifest")
    outputRoot = project.appendingPathComponent(".understudy/runs")
    runDir = outputRoot.appendingPathComponent(runId)
    let fm = FileManager.default
    try fm.createDirectory(at: runDir.appendingPathComponent("steps"), withIntermediateDirectories: true)
    try Data("<html>report</html>".utf8).write(to: runDir.appendingPathComponent("report.html"))
    try Data("{}".utf8).write(to: runDir.appendingPathComponent("result.json"))
    try Data("png-bytes".utf8).write(to: runDir.appendingPathComponent("steps/1.png"))
    playbook = project.appendingPathComponent("demo.feature.md")
    try Data("Feature: demo\n".utf8).write(to: playbook)
    let step = StepResult(index: 1, keyword: "Given", text: "x", line: 3, status: .passed, lane: .tree,
                          models: [ModelUsage(provider: "mlx:Qwen3-VL-2B", lane: .tree, latencyMs: 5), ModelUsage(provider: "mlx:Qwen3-VL-2B", lane: .tree, latencyMs: 6),
                                   ModelUsage(provider: "heuristic", lane: .heuristic, latencyMs: 1)])
    result = RunResult(runId: runId, tool: "t", playbookPath: playbook.path, playbookId: "demo", featureName: "demo",
                       device: DeviceInfo(id: "d", name: "iPhone", platform: .ios, osVersion: "27", state: "booted"), modelPolicy: "local",
                       startedAt: Date(timeIntervalSince1970: 1_800_000_000), durationMs: 1234, status: .passed,
                       scenarios: [ScenarioResult(name: "s", tags: [], status: .passed, steps: [step], durationMs: 10)], modelCalls: 2, memoryHits: 0)
  }
}

private func isolatedEnvironment(key: URL? = nil) -> [String: String] { key.map { [ManifestFiles.keyVariable: $0.path] } ?? [:] }

private func newKey(in dir: URL) throws -> (Curve25519.Signing.PrivateKey, URL) {
  let k = Curve25519.Signing.PrivateKey(), url = dir.appendingPathComponent("signing.key")
  try k.rawRepresentation.write(to: url)
  return (k, url)
}

extension EvidenceSuite {
  /// Under an org policy the attestation is written before sealing, so the manifest lists it; later additions
  /// under rerendered/ are shown as "not covered", never as verified.
  @Test func attestationIsSealedUnderAPolicyAndLaterFilesAreListedAsOutsideTheManifest() throws {
    let f = try Fixture()
    let policy = OrgPolicy(organisation: "Test Bank", issuedAt: Date(), modelPolicy: "offline")
    let lock = OrgPolicyLock(document: try SignedDocument.sign(policy, with: Curve25519.Signing.PrivateKey()), source: "t")
    try PolicyContext.$scoped.withValue(.locked(lock)) {
      _ = try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment())
    }
    let v = ManifestVerifier.verify(runDir: f.runDir)
    #expect(v.manifest?.files.contains { $0.path == EgressAttestation.fileName } == true)
    #expect(v.ok && v.outsideManifest.isEmpty)
    let re = RunEvidence.reportDirectory(for: f.runDir)
    try Data("{}".utf8).write(to: re.appendingPathComponent("sandbox.json"))
    let again = ManifestVerifier.verify(runDir: f.runDir)
    #expect(again.ok)                                                   // still intact
    #expect(again.outsideManifest == ["rerendered/sandbox.json"])
    #expect(again.summary.contains("not covered by the manifest"))
  }

  @Test func modelChecksumsComeFromTheModelLockWhenItKnowsTheModel() throws {
    let f = try Fixture()
    try FileManager.default.createDirectory(at: f.project.appendingPathComponent("config"), withIntermediateDirectories: true)
    try Data("""
    {"schema":"models-lock/1","models":[{"id":"tree-judge","repository":"mlx-community/Qwen3-VL-2B-Instruct-4bit","revision":"abc123",
      "files":[{"path":"README.md","bytes":1,"sha256":"00"},{"path":"model.safetensors","bytes":9,"sha256":"deadbeef"}]}]}
    """.utf8).write(to: f.project.appendingPathComponent("config/models.lock.json"))
    let sealed = try #require(try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment()))
    let tree = try #require(sealed.manifest.models.first { $0.name == "mlx:Qwen3-VL-2B" } ?? sealed.manifest.models.first { $0.name.hasPrefix("mlx:") })
    // The fixture's provider "mlx:Qwen3-VL-2B" is not in the lock: no hash invented.
    #expect(tree.sha256 == nil)
    let known = ManifestBuilder.lockedModels(near: f.playbook)
    #expect(known.sha["mlx:Qwen3-VL-2B-Instruct-4bit"] == "deadbeef" && known.revision["mlx:Qwen3-VL-2B-Instruct-4bit"] == "abc123")
    let entries = ManifestBuilder.models(of: f.result, checksums: ["mlx:Qwen3-VL-2B": "x"], versions: ["mlx:Qwen3-VL-2B": "r"])
    #expect(entries.first { $0.name == "mlx:Qwen3-VL-2B" }?.sha256 == "x")
  }

  @Test func noPolicyWritesNoAttestation() throws {
    let f = try Fixture()
    _ = try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment())
    #expect(!FileManager.default.fileExists(atPath: f.runDir.appendingPathComponent(EgressAttestation.fileName).path))
  }

  @Test func noKeyNoAuditFolderWritesOnlyAnUnsignedManifest() throws {
    let f = try Fixture()
    let sealed = try #require(try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment()))
    #expect(!sealed.signed)
    #expect(sealed.file.lastPathComponent == ManifestFiles.unsigned)
    #expect(!FileManager.default.fileExists(atPath: f.runDir.appendingPathComponent(ManifestFiles.signed).path))
    #expect(!FileManager.default.fileExists(atPath: f.project.appendingPathComponent(".understudy/audit").path), "no audit folder is created")
    #expect(sealed.manifest.auditHead == nil)
    let v = ManifestVerifier.verify(runDir: f.runDir)
    #expect(v.signature == .unsigned)
    #expect(v.filesIntact && v.ok, "\(v.summary)")
    #expect(!ManifestVerifier.verify(runDir: f.runDir, requireSigned: true).ok)
    #expect(v.summary.contains("unsigned"))
  }

  @Test func manifestRecordsPlaybookModelsAndFiles() throws {
    let f = try Fixture()
    let m = try #require(try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment())).manifest
    #expect(m.runId == f.result.runId)
    #expect(m.playbookSHA256 == CanonicalJSON.sha256Hex(Data("Feature: demo\n".utf8)))
    #expect(m.policy == "local")
    #expect(m.files.map(\.path) == ["report.html", "result.json", "steps/1.png"])
    #expect(m.files.allSatisfy { $0.sha256.count == 64 })
    #expect(m.models.count == 2, "the repeated mlx model is listed once")
    #expect(m.models.contains { $0.lane == "L1" && $0.name == "mlx:Qwen3-VL-2B" && $0.sha256 == nil })
    #expect(m.engineVersion == Brand.version)
  }

  @Test func signedManifestVerifiesAndReportsEveryKindOfChange() throws {
    let f = try Fixture()
    let (key, keyFile) = try newKey(in: f.project)
    let sealed = try #require(try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment(key: keyFile)))
    #expect(sealed.signed)
    #expect(sealed.file.lastPathComponent == ManifestFiles.signed)
    #expect(!FileManager.default.fileExists(atPath: f.runDir.appendingPathComponent(ManifestFiles.unsigned).path))
    let good = ManifestVerifier.verify(runDir: f.runDir, trusted: [key.publicKey], requireSigned: true)
    #expect(good.signature == .valid(keyId: Signing.keyId(key.publicKey)))
    #expect(good.ok)

    // without a trusted key the signature is NOT reported as verified
    let unchecked = ManifestVerifier.verify(runDir: f.runDir)
    #expect(unchecked.signature == .untrusted(keyId: Signing.keyId(key.publicKey)))
    #expect(unchecked.summary.contains("not checked"))
    #expect(!ManifestVerifier.verify(runDir: f.runDir, requireSigned: true).ok)

    // a key the verifier does not trust
    let other = ManifestVerifier.verify(runDir: f.runDir, trusted: [Curve25519.Signing.PrivateKey().publicKey])
    if case .invalid = other.signature {} else { Issue.record("a signature by an untrusted key must be invalid") }
    #expect(!other.ok)

    try Data("<html>forged</html>".utf8).write(to: f.runDir.appendingPathComponent("report.html"))
    try FileManager.default.removeItem(at: f.runDir.appendingPathComponent("steps/1.png"))
    try Data("extra".utf8).write(to: f.runDir.appendingPathComponent("steps/2.png"))
    let bad = ManifestVerifier.verify(runDir: f.runDir, trusted: [key.publicKey])
    #expect(bad.modified == ["report.html"])
    #expect(bad.missing == ["steps/1.png"])
    #expect(bad.added == ["steps/2.png"])
    #expect(bad.signature == .valid(keyId: Signing.keyId(key.publicKey)), "the manifest itself is intact")
    #expect(!bad.ok)
    #expect(bad.summary.contains("modified: report.html"))
  }

  @Test func tamperedSignedManifestIsInvalid() throws {
    let f = try Fixture()
    let (key, keyFile) = try newKey(in: f.project)
    try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment(key: keyFile))
    let url = f.runDir.appendingPathComponent(ManifestFiles.signed)
    var text = try String(contentsOf: url, encoding: .utf8)
    // the attacker swaps the recorded hash of the report so it matches their forged file
    let forged = Data("<html>forged</html>".utf8)
    try forged.write(to: f.runDir.appendingPathComponent("report.html"))
    let original = CanonicalJSON.sha256Hex(Data("<html>report</html>".utf8))
    text = text.replacingOccurrences(of: original, with: CanonicalJSON.sha256Hex(forged))
    try text.write(to: url, atomically: true, encoding: .utf8)
    let v = ManifestVerifier.verify(runDir: f.runDir, trusted: [key.publicKey])
    if case .invalid = v.signature {} else { Issue.record("an edited manifest must fail its signature") }
    #expect(v.modified.isEmpty, "the hashes now match, which is exactly why the signature matters")
    #expect(!v.ok)
  }

  @Test func unusableKeyFallsBackToUnsigned() throws {
    let f = try Fixture()
    let bogus = f.project.appendingPathComponent("bad.key")
    try Data("short".utf8).write(to: bogus)
    let sealed = try #require(try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment(key: bogus)))
    #expect(!sealed.signed)
    #expect(throws: Error.self) { try ManifestKeys.fromEnvironment(isolatedEnvironment(key: bogus)) }
  }

  @Test func keyFilesAcceptRawHexAndBase64() throws {
    let k = Curve25519.Signing.PrivateKey()
    #expect(ManifestKeys.parse(k.rawRepresentation) == k.rawRepresentation)
    #expect(ManifestKeys.parse(Data(k.rawRepresentation.map { String(format: "%02x", $0) }.joined().utf8)) == k.rawRepresentation)
    #expect(ManifestKeys.parse(Data((k.rawRepresentation.base64EncodedString() + "\n").utf8)) == k.rawRepresentation)
    let dir = auditScratchDir("keys")
    let pub = try ManifestKeys.generate(at: dir.appendingPathComponent("k/signing.key").path)
    let loaded = try ManifestKeys.publicKey(atPath: dir.appendingPathComponent("k/signing.key.pub").path)
    #expect(loaded.rawRepresentation == pub.rawRepresentation)
    let perms = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("k/signing.key").path)[.posixPermissions] as? Int
    #expect(perms == 0o600)
    #expect(throws: Error.self) { try ManifestKeys.generate(at: dir.appendingPathComponent("k/signing.key").path) }
  }

  @Test func auditChainRecordsTheRunAndAnchorsTheManifest() throws {
    let f = try Fixture()
    let auditDir = f.project.appendingPathComponent(".understudy/audit")
    useTestIdentity()
    // a pre-existing audit folder switches the chain on (the same switch `understudy audit init` flips)
    _ = try AuditChain(directory: auditDir).append(kind: "approval", actor: "alice@example.com", subject: "proposal-7", detail: ["playbook": "demo"])
    try Data(#"{"time":"2026-12-22T09:00:01Z","tool":"shop.reset","purpose":"setup","policy":"allowed","ok":true,"arguments":{"password":"hunter2"},"error":null}"#.utf8 + [0x0A])
      .write(to: f.runDir.appendingPathComponent("tools.jsonl"))
    try Data(#"{"at":"2026-12-22T09:00:02Z","decision":"blocked","rule":"Delete account","targetLabel":"Delete account","reason":"typed hunter2"}"#.utf8 + [0x0A])
      .write(to: f.runDir.appendingPathComponent("guard.jsonl"))
    try Data(#"{"decision":"blocked","destination":"api.example.com"}"#.utf8 + [0x0A] + #"{"decision":"allowed","destination":"localhost"}"#.utf8 + [0x0A])
      .write(to: f.runDir.appendingPathComponent("egress.jsonl"))

    let (key, keyFile) = try newKey(in: f.project)
    let sealed = try #require(try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment(key: keyFile)))
    let chain = AuditChain(directory: auditDir)
    let records = try chain.records()
    #expect(records.map(\.kind) == ["approval", "run.start", "tool.call", "guard", "egress", "run.end", "manifest"])
    #expect(try chain.verify().ok)
    #expect(sealed.manifest.auditHead == records[5].hash, "the manifest anchors the run.end record")
    #expect(sealed.manifest.approvals == ["proposal-7"])
    #expect(sealed.manifest.egress == ["attempted": 2, "blocked": 1, "allowed": 1])
    #expect(records[2].detail["tool"] == "shop.reset" && records[2].detail["ok"] == "true")
    let dump = String(decoding: try Data(contentsOf: chain.file), as: UTF8.self)
    #expect(!dump.contains("hunter2"), "arguments, typed text and error messages never enter the chain")
    #expect(records[1].actor == "alice@example.com" && records[1].detail["identity"] == "self-asserted")

    #expect(ManifestVerifier.verify(runDir: f.runDir, trusted: [key.publicKey], auditDirectory: auditDir).ok)

    // someone deletes the last two audit records: the chain alone looks fine, the anchored head is gone
    var lines = dump.split(separator: "\n").map(String.init)
    lines.removeLast(2)
    try (lines.joined(separator: "\n") + "\n").write(to: chain.file, atomically: true, encoding: .utf8)
    #expect(try chain.verify().ok)
    let v = ManifestVerifier.verify(runDir: f.runDir, trusted: [key.publicKey], auditDirectory: auditDir)
    #expect(v.auditProblems.contains { $0.kind == .truncated })
    #expect(!v.ok)
  }

  @Test func auditIsOnWhenAKeyIsSet() throws {
    let f = try Fixture()
    let (_, keyFile) = try newKey(in: f.project)
    try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment(key: keyFile))
    let chain = AuditChain(directory: f.project.appendingPathComponent(".understudy/audit"))
    #expect(try chain.records().map(\.kind) == ["run.start", "run.end", "manifest"])
  }

  @Test func policyRequiringSignaturesLeavesARecordWhenThereIsNoKey() throws {
    let f = try Fixture()
    let auditDir = f.project.appendingPathComponent(".understudy/audit")
    Audit.configure(directory: auditDir)
    RunEvidence.requireSigned = { true }
    defer { Audit.configure(directory: nil); RunEvidence.requireSigned = { false } }
    let sealed = try #require(try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment()))
    #expect(!sealed.signed)
    #expect(try AuditChain(directory: auditDir).records().contains { $0.kind == "policy" && $0.detail["event"] == "manifest-unsigned" })
  }

  // MARK: re-render

  @Test func rerenderOfASealedRunLeavesSignedFilesUntouched() throws {
    let f = try Fixture()
    let (key, keyFile) = try newKey(in: f.project)
    try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment(key: keyFile))
    let out = RunEvidence.reportDirectory(for: f.runDir)
    #expect(out.lastPathComponent == ManifestFiles.rerendered)
    // what `understudy report` does: write fresh reports into the returned folder
    try Data("<html>new report</html>".utf8).write(to: out.appendingPathComponent("report.html"))
    try Data("junit".utf8).write(to: out.appendingPathComponent("junit.xml"))
    #expect(try String(contentsOf: f.runDir.appendingPathComponent("report.html"), encoding: .utf8) == "<html>report</html>")
    let v = ManifestVerifier.verify(runDir: f.runDir, trusted: [key.publicKey], requireSigned: true)
    #expect(v.ok, "\(v.summary)")
    #expect(v.added.isEmpty)
    // screenshots of the original resolve from the rerendered folder
    #expect(try String(contentsOf: out.appendingPathComponent("steps/1.png"), encoding: .utf8) == "png-bytes")
    // doing it again is fine
    #expect(RunEvidence.reportDirectory(for: f.runDir) == out)
    #expect(ManifestVerifier.verify(runDir: f.runDir, trusted: [key.publicKey]).ok)
  }

  @Test func rerenderOfAnUnsealedRunStaysInPlace() throws {
    let f = try Fixture()
    #expect(RunEvidence.reportDirectory(for: f.runDir) == f.runDir)
    #expect(!RunEvidence.isSealed(f.runDir))
    #expect(!FileManager.default.fileExists(atPath: f.runDir.appendingPathComponent(ManifestFiles.rerendered).path))
  }

  @Test func resealKeepsTheAnchorAndRefusesToDowngrade() throws {
    let f = try Fixture()
    let (key, keyFile) = try newKey(in: f.project)
    let first = try #require(try RunEvidence.seal(f.result, outputRoot: f.outputRoot, environment: isolatedEnvironment(key: keyFile)))
    try Data("<xml/>".utf8).write(to: f.runDir.appendingPathComponent("allure.json"))
    #expect(!ManifestVerifier.verify(runDir: f.runDir, trusted: [key.publicKey]).ok)
    #expect(throws: Error.self) { try RunEvidence.reseal(runDir: f.runDir, result: f.result, environment: isolatedEnvironment()) }
    let again = try #require(try RunEvidence.reseal(runDir: f.runDir, result: f.result, environment: isolatedEnvironment(key: keyFile)))
    #expect(again.manifest.auditHead == first.manifest.auditHead)
    #expect(again.manifest.files.contains { $0.path == "allure.json" })
    #expect(ManifestVerifier.verify(runDir: f.runDir, trusted: [key.publicKey]).ok)
  }

  @Test func missingManifestIsReported() throws {
    let f = try Fixture()
    let v = ManifestVerifier.verify(runDir: f.runDir)
    #expect(!v.manifestFound && !v.ok)
    #expect(v.summary.contains("no manifest"))
  }
}
