// The end-of-run hook: audit records for the run, then the manifest. Everything here is best effort and never changes a
// run's result. With no signing key, no policy and no `audit/` folder, the only effect is an unsigned `manifest.json`.
import Foundation
import CryptoKit
import UnderstudyCore

extension RunEvidence {
  /// The org policy sets these; they stay nil/false until one is loaded.
  nonisolated(unsafe) public static var orgPolicyHash: @Sendable () -> String? = { nil }
  /// `OrgPolicy.requireSignedManifests`. When true and no key is available the run is still sealed (unsigned) but a `policy`
  /// audit record and a warning say so.
  nonisolated(unsafe) public static var requireSigned: @Sendable () -> Bool = { false }

  public struct Sealed: Sendable {
    public var manifest: RunManifest
    public var file: URL
    public var signed: Bool
    public var auditHead: String?
  }

  /// The chain used for this output root, or nil when auditing is off: it is on when the process configured one
  /// (`Audit.configure`), when `<outputRoot>/../audit` exists, or when a signing key is set.
  static func chain(outputRoot: URL, keyPresent: Bool) -> AuditChain? {
    if let c = Audit.chain { return c }
    let dir = AuditChain.directory(besideRunsAt: outputRoot)
    if keyPresent || FileManager.default.fileExists(atPath: dir.appendingPathComponent("audit.jsonl").path) { return AuditChain(directory: dir) }
    return nil
  }

  /// Never throws: a problem is reported on stderr and the run keeps its result.
  public static func sealQuietly(_ result: RunResult, outputRoot: String) {
    do { try seal(result, outputRoot: URL(fileURLWithPath: outputRoot)) } catch { fputs("warning: run evidence not sealed: \(error)\n", stderr) }
  }

  @discardableResult
  public static func seal(_ result: RunResult, outputRoot: URL, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Sealed? {
    let runDir = outputRoot.appendingPathComponent(result.runId, isDirectory: true)
    guard FileManager.default.fileExists(atPath: runDir.path) else { return nil }
    var key: Curve25519.Signing.PrivateKey?
    var keyProblem: String?
    do { key = try ManifestKeys.fromEnvironment(environment) } catch { keyProblem = "\(error)" }
    let chain = chain(outputRoot: outputRoot, keyPresent: key != nil || keyProblem != nil)

    var head: String?
    var approvals: [String] = []
    if let chain {
      head = ingest(result, runDir: runDir, into: chain)
      approvals = ((try? chain.records()) ?? []).filter {
        $0.kind == "approval" && ($0.detail["decision"] ?? "accepted") == "accepted" && ($0.detail["playbook"] == result.playbookId || $0.detail["playbook"] == result.playbookPath)
      }.map(\.subject)
    }
    // Under an org policy the egress attestation is written before sealing, so the manifest covers it. (The sandbox
    // result is measured from outside after the run; `attest` and `zero-egress.sh` add it under rerendered/, not sealed.)
    if PolicyContext.gate != nil, !FileManager.default.fileExists(atPath: runDir.appendingPathComponent(EgressAttestation.fileName).path) {
      do { try EgressAttestation.build(for: result, runDir: runDir, sandboxFolders: []).write(to: runDir) }
      catch { fputs("warning: egress attestation not written: \(error)\n", stderr) }
    }
    let manifest = try ManifestBuilder.build(runDir: runDir, result: result, auditHead: head, orgPolicyHash: orgPolicyHash(),
                                             approvals: Array(Set(approvals)))
    let file = try ManifestBuilder.write(manifest, to: runDir, key: key)
    if let keyProblem { fputs("warning: \(keyProblem); the manifest is unsigned\n", stderr) }
    if let chain {
      let hash = (try? Data(contentsOf: file)).map(CanonicalJSON.sha256Hex) ?? ""
      Audit.append(to: chain, kind: "manifest", subject: result.runId,
                   detail: ["file": file.lastPathComponent, "sha256": hash, "signed": key == nil ? "no" : "yes", "files": String(manifest.files.count)])
      if key == nil, requireSigned() {
        Audit.append(to: chain, kind: "policy", subject: result.runId, detail: ["event": "manifest-unsigned", "reason": "signed manifests are required but no signing key is available"])
      }
    }
    if key == nil, requireSigned() { fputs("warning: signed manifests are required by policy but no signing key is available; \(result.runId) has an unsigned manifest\n", stderr) }
    return Sealed(manifest: manifest, file: file, signed: key != nil, auditHead: head)
  }

  /// Run start, the tool calls and guard decisions of the run (from `tools.jsonl` and `guard.jsonl`, reduced to names and
  /// outcomes: never arguments, typed text or error messages), an egress summary, and run end. Returns the hash of `run.end`.
  static func ingest(_ r: RunResult, runDir: URL, into chain: AuditChain) -> String? {
    Audit.append(to: chain, kind: "run.start", subject: r.runId, detail: ["playbook": r.playbookPath, "policy": r.modelPolicy, "device": r.device.name], at: r.startedAt)
    for o in jsonLines(runDir.appendingPathComponent("tools.jsonl")) {
      Audit.append(to: chain, kind: "tool.call", subject: r.runId, detail: [
        "tool": o["tool"] as? String ?? "?", "purpose": o["purpose"] as? String ?? "", "policy": o["policy"] as? String ?? "",
        "ok": (o["ok"] as? Bool).map { $0 ? "true" : "false" } ?? "?"], at: date(o["time"]) ?? Date())
    }
    for o in jsonLines(runDir.appendingPathComponent("guard.jsonl")) {
      var d = ["decision": o["decision"] as? String ?? "?"]
      for k in ["rule", "tool", "targetRole"] { if let v = o[k] as? String { d[k] = v } }
      Audit.append(to: chain, kind: "guard", subject: r.runId, detail: d, at: date(o["at"]) ?? Date())
    }
    let egress = ManifestBuilder.egressCounts(runDir: runDir)
    if !egress.isEmpty {
      Audit.append(to: chain, kind: "egress", subject: r.runId, detail: egress.mapValues(String.init))
    }
    return Audit.append(to: chain, kind: "run.end", subject: r.runId, detail: [
      "status": r.status.rawValue, "modelCalls": String(r.modelCalls), "memoryHits": String(r.memoryHits),
      "durationMs": String(Int(r.durationMs)), "playbook": r.playbookPath])?.hash
  }

  static func jsonLines(_ url: URL) -> [[String: Any]] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
  }
  static func date(_ any: Any?) -> Date? { (any as? String).flatMap { ISO8601DateFormatter().date(from: $0) } }

  /// Builds the manifest again after files were added to a sealed run on purpose (extra report formats of `run --allure`…).
  /// Keeps the audit head, approvals and policy hash of the original; refuses to turn a signed manifest into an unsigned one.
  @discardableResult
  public static func reseal(runDir: URL, result: RunResult, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Sealed? {
    guard hasManifest(runDir) else { return nil }
    let wasSigned = FileManager.default.fileExists(atPath: runDir.appendingPathComponent(ManifestFiles.signed).path)
    let old = ManifestVerifier.verify(runDir: runDir).manifest
    let key = try ManifestKeys.fromEnvironment(environment)
    if wasSigned, key == nil {
      throw UnderstudyError("manifest.reseal", "this run has a signed manifest; set \(ManifestFiles.keyVariable) to seal the new files, or leave them out (reports of a sealed run go to \(ManifestFiles.rerendered)/)")
    }
    var m = try ManifestBuilder.build(runDir: runDir, result: result, auditHead: old?.auditHead, orgPolicyHash: old?.orgPolicyHash,
                                      approvals: old?.approvals ?? [])
    m.createdAt = Date()
    let file = try ManifestBuilder.write(m, to: runDir, key: key)
    let outputRoot = runDir.deletingLastPathComponent()
    if let chain = chain(outputRoot: outputRoot, keyPresent: key != nil) {
      Audit.append(to: chain, kind: "manifest", subject: result.runId, detail: ["file": file.lastPathComponent, "event": "resealed", "signed": key == nil ? "no" : "yes", "files": String(m.files.count)])
    }
    return Sealed(manifest: m, file: file, signed: key != nil, auditHead: m.auditHead)
  }
}
