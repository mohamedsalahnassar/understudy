import Foundation
import Testing
import GovernanceKit
import UnderstudyCore
@testable import Engine

/// The end-of-run hook in `RunSession.execute`: with no signing key, no policy and no audit folder the only addition to a run
/// folder is an unsigned manifest; an existing audit folder switches the chain on.
@Suite struct ManifestHookTests {
  let project = FileManager.default.temporaryDirectory.appendingPathComponent("engine-manifest-\(UUID().uuidString)")
  var runs: URL { project.appendingPathComponent(".understudy/runs") }

  func run() async throws -> RunResult {
    let playbook = PlaybookRunTests.playbooks.appendingPathComponent("login" + Brand.playbookExtension).path
    let r = RunRequest(playbookPath: playbook, policy: .offline, outputRoot: runs.path,
                       memoryRoot: project.appendingPathComponent(".understudy/memory").path)
    return try await RunSession.execute(r, provider: SimulatedDeviceProvider(), timing: Bench.shortWindows)
  }

  @Test func plainRunGetsAnUnsignedManifestAndNothingElse() async throws {
    defer { try? FileManager.default.removeItem(at: project) }
    let r = try await run()
    let dir = runs.appendingPathComponent(r.runId)
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(ManifestFiles.unsigned).path))
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(ManifestFiles.signed).path))
    #expect(!FileManager.default.fileExists(atPath: project.appendingPathComponent(".understudy/audit").path))
    let v = ManifestVerifier.verify(runDir: dir)
    #expect(v.ok && v.signature == .unsigned, "\(v.summary)")
    #expect(v.manifest?.files.contains { $0.path == "result.json" } == true)
    #expect(v.manifest?.policy == "offline")
  }

  @Test func existingAuditFolderRecordsTheRunAndAnchorsTheManifest() async throws {
    defer { try? FileManager.default.removeItem(at: project) }
    let audit = project.appendingPathComponent(".understudy/audit")
    try AuditChain(directory: audit).append(kind: "policy", actor: "test", subject: "audit", detail: ["event": "audit-enabled"])
    let r = try await run()
    let chain = AuditChain(directory: audit)
    let kinds = try chain.records().map(\.kind)
    #expect(kinds.first == "policy" && kinds.suffix(2) == ["run.end", "manifest"] && kinds.contains("run.start"), "\(kinds)")
    let dir = runs.appendingPathComponent(r.runId)
    let v = ManifestVerifier.verify(runDir: dir, auditDirectory: audit)
    #expect(v.ok && v.auditAnchorChecked, "\(v.summary)")
  }
}
