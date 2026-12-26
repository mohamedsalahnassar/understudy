// One planted egress attempt per inventoried path (docs/development/egress-inventory.md), all under one locked org
// policy (offline, loopback only, no remote sync). Every attempt must be recorded and blocked, and nothing may execute:
// each would-be child is a script that leaves a marker file if it ever runs, and each HTTP destination is unresolvable.
import CryptoKit
import XCTest
import GovernanceKit
import UnderstudyCore
@testable import Engine
@testable import ModelKit
@testable import ReportKit
@testable import ToolKit

final class EgressPlantedTests: MemorySyncCase {
  func lockedOffline() throws -> OrgPolicyLock {
    let p = OrgPolicy(organisation: "Planted Bank", issuedAt: Date(timeIntervalSince1970: 1_800_000_000), modelPolicy: "offline",
                      approvedProviders: [], egressAllow: ["loopback"], denyActions: [], allowRemoteSync: false)
    return OrgPolicyLock(document: try SignedDocument.sign(p, with: Curve25519.Signing.PrivateKey()), source: "test")
  }

  /// An executable that writes `marker` if it is ever started.
  func trap(_ name: String) throws -> (exe: URL, marker: URL) {
    let exe = scratch.appendingPathComponent(name), marker = scratch.appendingPathComponent("\(name).ran")
    try "#!/bin/sh\ntouch '\(marker.path)'\necho '{}'\n".write(to: exe, atomically: true, encoding: .utf8)
    _ = Shell.run("/bin/chmod", ["+x", exe.path])
    return (exe, marker)
  }

  func git(_ dir: URL?, _ args: [String]) -> String {
    var full = ["-c", "user.name=Test", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"]
    if let dir { full += ["-C", dir.path] }
    return Shell.run("git", full + args, timeout: 60).stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func testEveryInventoriedPathIsBlockedAndNothingExecutes() async throws {
    let lock = try lockedOffline()
    let log = lock.gate.log
    log.attach(scratch.appendingPathComponent("egress.jsonl"))
    var markers: [URL] = []
    var planted: [String] = []

    try await PolicyContext.$scoped.withValue(.locked(lock)) {
      // 1. Codex CLI (frontier lane)
      let codex = try trap("codex"); markers.append(codex.marker); planted.append("ModelKit.CodexCLIProvider")
      do {
        _ = try await CodexCLIProvider.run(codex.exe.path, ["exec"], CodexRequest(prompt: "p", schema: "{}", image: nil),
                                           environment: [:], timeoutSeconds: 5)
        XCTFail("codex ran")
      } catch is EgressBlocked {}

      // 2. Claude CLI (frontier judge)
      let claude = try trap("claude"); markers.append(claude.marker); planted.append("ModelKit.ClaudeCLIJudge")
      do { _ = try await ClaudeCLIJudge.run(claude.exe.path, ["-p"], Data(), environment: [:], timeoutSeconds: 5); XCTFail("claude ran") }
      catch is EgressBlocked {}

      // 3. MLX sidecar (local lane): offline allows no local model server either
      let python = try trap("python"); markers.append(python.marker); planted.append("ModelKit.MLXSidecar")
      let server = scratch.appendingPathComponent("server.py"); try Data().write(to: server)
      let sidecar = MLXSidecar(port: 1, environment: [ModelEnv.name("PYTHON"): python.exe.path, ModelEnv.name("SIDECAR"): server.path])
      do { try await sidecar.warmUp(); XCTFail("sidecar started") } catch is EgressBlocked {}

      // 4-6. Tool catalogue: an OpenAPI call to a non-loopback host, an MCP server, a script tool
      let mcp = try trap("mcp-server"), script = try trap("seed-tool")
      markers += [mcp.marker, script.marker]
      planted += ["ToolKit.OpenAPIAdapter", "ToolKit.MCPAdapter", "ToolKit.ScriptAdapter"]
      let suite = folder("suite/.suite")
      try """
      openapi: 3.0.0
      info: { title: t, version: "1" }
      paths:
        /ping:
          get:
            operationId: ping
            responses: { "200": { description: ok } }
      """.write(to: suite.appendingPathComponent("api.yaml"), atomically: true, encoding: .utf8)
      try """
      environments:
        t: { base_url: "http://egress-planted.invalid:9" }
      sources:
        - openapi: api.yaml
          name: api
          allow: [ping]
        - mcp:
            name: m
            command: \(mcp.exe.path)
            tools: [x]
        - script:
            name: seed
            run: "\(script.exe.path)"
      policy:
        read_only_by_default: false
      """.write(to: suite.appendingPathComponent("tools.yaml"), atomically: true, encoding: .utf8)
      let catalog = try SuiteToolCatalog.discover(ToolCatalogOptions(toolsFile: suite.appendingPathComponent("tools.yaml")))
      let api = await catalog.call("api.ping", argumentsJSON: "{}", purpose: .check)
      XCTAssertFalse(api.ok); XCTAssertTrue(api.error?.contains("egress blocked") == true, api.error ?? "")
      let errors = await catalog.sourceErrors()
      XCTAssertTrue(errors["m"]?.contains("egress blocked") == true, "\(errors)")
      // A refusal by the policy is final: a policy denial (blocks at once), never an environment error that is retried.
      let refused = await catalog.call("m.x", argumentsJSON: "{}", purpose: .check)
      XCTAssertTrue(refused.isPolicyDenial && !refused.isEnvironmentError, "\(refused.error ?? "") / \(refused.policy ?? "")")
      let seed = await catalog.call("seed.run", argumentsJSON: "{}", purpose: .prerequisite)
      XCTAssertFalse(seed.ok); XCTAssertTrue(seed.error?.contains("egress blocked") == true, seed.error ?? "")
      await catalog.shutdown()

      // 7. OTLP export to a remote collector (the run's own policy would allow it; the org lock does not)
      planted.append("ReportKit.OTelExport")
      let result = RunResult(runId: "r", tool: "t", playbookPath: "p", playbookId: "p", featureName: "f",
                             device: DeviceInfo(id: "d", name: "d", platform: .ios, osVersion: "1", state: "booted"),
                             modelPolicy: "frontier", startedAt: Date(), durationMs: 1, status: .passed, scenarios: [], modelCalls: 0, memoryHits: 0)
      do { _ = try await OTelExport.post(result, to: "http://collector.egress-planted.invalid:4318"); XCTFail("trace sent") } catch is EgressBlocked {}
    }

    // 8. memory sync to a non-local remote; 9. review export --open-pr (push + gh). Synchronous APIs.
    let gh = try trap("gh"); markers.append(gh.marker)
    planted += ["Engine.MemorySync", "Engine.ReviewExport"]
    try PolicyContext.$scoped.withValue(.locked(lock)) {
      XCTAssertThrowsError(try MemorySync.sync(workDir: folder("work"), repo: "https://git.egress-planted.invalid/memory.git")) {
        XCTAssertTrue($0 is EgressBlocked, "\($0)")
      }
      let project = folder("project")
      _ = git(project, ["init", "-q", "-b", "main"])
      let pb = project.appendingPathComponent("playbooks"); try FileManager.default.createDirectory(at: pb, withIntermediateDirectories: true)
      try "---\nid: login\n---\n# Feature: Login\n\n## Scenario: Sign in\n\n* When I tap \"Login\"\n".write(to: pb.appendingPathComponent("login.feature.md"), atomically: true, encoding: .utf8)
      _ = git(project, ["add", "."]); _ = git(project, ["commit", "-q", "-m", "playbooks"])
      _ = git(project, ["remote", "add", "origin", "https://git.egress-planted.invalid/tests.git"])
      let work = project.appendingPathComponent(".understudy")
      let store = ProposalStore(root: work)
      try store.add(Proposal(id: "p1", createdAt: Date(timeIntervalSince1970: 1), runId: "run-p1", playbookPath: "playbooks/login.feature.md", playbookId: "login",
                             scenario: "Sign in", stepIndex: 0, stepText: "I tap \"Login\"", kind: .renamed, summary: "s", before: "a", after: "b",
                             playbookEdit: "change this step to: When I tap \"Sign in\"", evidence: []))
      _ = try store.accept(id: "p1")
      XCTAssertThrowsError(try ReviewExport.run(project: project, workDir: work, options: ReviewExportOptions(repo: project, branch: "fix", openPR: true, gh: gh.exe.path))) {
        XCTAssertTrue($0 is EgressBlocked, "\($0)")
      }
    }

    // 10. model download (scripts/setup-models.sh asks `policy check modelDownload huggingface.co`, which is this decision)
    planted.append("scripts/setup-models.sh")
    _ = lock.gate.check(channel: .modelDownload, destination: "https://huggingface.co/mlx-community/Qwen3-VL-2B-Instruct-4bit", component: "scripts/setup-models.sh")

    let records = EgressLog.read(scratch.appendingPathComponent("egress.jsonl"))
    let executed = markers.filter { FileManager.default.fileExists(atPath: $0.path) }
    let counts = EgressLog.counts(records)
    print("planted egress: \(planted.count) paths, attempted \(counts["attempted"]!), blocked \(counts["blocked"]!), allowed \(counts["allowed"]!), executed \(executed.count)")
    for r in records { print("  \(r.decision.rawValue) \(r.channel.rawValue) \(r.component) → \(r.destination)") }
    XCTAssertEqual(Set(records.map(\.component)), Set(planted), "one record per planted path")
    XCTAssertEqual(counts["attempted"], counts["blocked"])
    XCTAssertEqual(counts["allowed"], 0)
    XCTAssertEqual(executed, [], "a planted child process ran")
  }

  /// Under locks that allow the engine's own children (frontier with approved providers, remote sync), a tool source
  /// named like one of them gets nothing: script tools and MCP servers called codex, claude, mlx-sidecar, git or gh, and
  /// the 1Password CLI for `secret://op/…`, are all refused, and none runs.
  func testToolSourcesCannotBorrowTheEngineNames() async throws {
    let p = OrgPolicy(organisation: "Permissive Bank", issuedAt: Date(timeIntervalSince1970: 1_800_000_000), modelPolicy: "frontier",
                      approvedProviders: ["codex", "claude"], egressAllow: ["loopback"], denyActions: [], allowRemoteSync: true)
    let lock = OrgPolicyLock(document: try SignedDocument.sign(p, with: Curve25519.Signing.PrivateKey()), source: "test")
    lock.gate.log.attach(scratch.appendingPathComponent("egress.jsonl"))
    let bin = folder("bin")
    var markers: [URL] = []
    func trapIn(_ name: String) throws -> URL {
      let exe = bin.appendingPathComponent(name), marker = scratch.appendingPathComponent("\(name).ran")
      try "#!/bin/sh\ntouch '\(marker.path)'\necho '{}'\n".write(to: exe, atomically: true, encoding: .utf8)
      _ = Shell.run("/bin/chmod", ["+x", exe.path]); markers.append(marker)
      return exe
    }
    let names = ["codex", "mlx-sidecar", "git", "gh"]
    for n in names { _ = try trapIn(n) }
    let claude = try trapIn("claude"), op = try trapIn("op")
    let suite = folder("suite2/.suite")
    try (["sources:"] + names.map { "  - script:\n      name: s-\($0)\n      run: \"\(bin.appendingPathComponent($0).path)\"" }
         + ["  - mcp:\n      name: m-claude\n      command: \(claude.path)\n      tools: [x]", "policy:\n  read_only_by_default: false"])
      .joined(separator: "\n").write(to: suite.appendingPathComponent("tools.yaml"), atomically: true, encoding: .utf8)
    try await PolicyContext.$scoped.withValue(.locked(lock)) {
      let c = try SuiteToolCatalog.discover(ToolCatalogOptions(toolsFile: suite.appendingPathComponent("tools.yaml")))
      for n in names {
        let r = await c.call("s-\(n).run", argumentsJSON: "{}", purpose: .manual)
        XCTAssertFalse(r.ok, n); XCTAssertTrue(r.error?.contains("egress blocked") == true, "\(n): \(r.error ?? "")")
      }
      let errors = await c.sourceErrors()
      XCTAssertTrue(errors["m-claude"]?.contains("egress blocked") == true, "\(errors)")
      await c.shutdown()
      do {
        _ = try await SuiteSecretResolver(environment: ["PATH": bin.path]).resolve("secret://op/vault/item/field")
        XCTFail("op ran")
      } catch { XCTAssertTrue("\(error)".contains("egress blocked"), "\(error)") }
      // The engine's own children are still allowed by this lock.
      XCTAssertEqual(lock.gate.decide(channel: .process, destination: "codex", component: "ModelKit.CodexCLIProvider").decision, .allowed)
      XCTAssertEqual(lock.gate.decide(channel: .process, destination: "gh", component: "Engine.ReviewExport").decision, .allowed)
    }
    _ = op
    let records = EgressLog.read(scratch.appendingPathComponent("egress.jsonl"))
    let counts = EgressLog.counts(records)
    print("borrowed names: attempted \(counts["attempted"]!), blocked \(counts["blocked"]!), allowed \(counts["allowed"]!), executed \(markers.filter { FileManager.default.fileExists(atPath: $0.path) }.count)")
    XCTAssertEqual(counts["attempted"], 6); XCTAssertEqual(counts["blocked"], 6)
    XCTAssertEqual(markers.filter { FileManager.default.fileExists(atPath: $0.path) }, [])
  }

  func testWithoutAPolicyNothingIsRecordedOrChanged() throws {
    try PolicyContext.$scoped.withValue(.absent) {
      XCTAssertNil(Egress.check(.http, "https://example.com", component: "t"))
      XCTAssertNoThrow(try Egress.require(.process, "codex", component: "t"))
      var r = RunRequest(playbookPath: "p", policy: .frontier, outputRoot: "o", memoryRoot: "m")
      try EngineGovernance.cap(&r)
      XCTAssertEqual(r.policy, .frontier)
    }
  }

  func testFrontierNeedsAnApprovedProvider() throws {
    let p = OrgPolicy(organisation: "B", issuedAt: Date(), modelPolicy: "frontier", approvedProviders: [], egressAllow: ["loopback"])
    let lock = OrgPolicyLock(document: try SignedDocument.sign(p, with: Curve25519.Signing.PrivateKey()), source: "t")
    try PolicyContext.$scoped.withValue(.locked(lock)) {
      XCTAssertThrowsError(try Factory.lanes(for: .frontier))
      XCTAssertNoThrow(try Factory.lanes(for: .auto))          // falls back to local lanes
    }
  }

  func testOrgDenyActionsCoverToolCalls() async throws {
    let p = OrgPolicy(organisation: "B", issuedAt: Date(), modelPolicy: "offline", denyActions: ["*.wire_transfer"])
    let lock = OrgPolicyLock(document: try SignedDocument.sign(p, with: Curve25519.Signing.PrivateKey()), source: "t")
    final class Base: ToolCatalog, @unchecked Sendable {
      var called = 0
      func tools() async throws -> [ToolSpec] { [ToolSpec(name: "bank.wire_transfer", source: "bank", kind: .script, description: "")] }
      func search(_ q: String, prefer: [String], limit: Int) async throws -> [ToolSpec] { [] }
      func call(_ tool: String, argumentsJSON: String, purpose: ToolCallPurpose) async -> ToolCallRecord {
        called += 1
        return ToolCallRecord(id: "1", tool: tool, purpose: purpose, argumentsJSON: "{}", ok: true, attempts: 1, startedAt: Date(), durationMs: 0)
      }
    }
    let base = Base()
    let rec = await PolicyContext.$scoped.withValue(.locked(lock)) {
      await GuardedToolCatalog(base, rules: BuiltinGuardRules.rules + EngineGovernance.orgRules, confirm: GuardConfirm.decline)
        .call("bank.wire_transfer", argumentsJSON: "{}", purpose: .prerequisite)
    }
    XCTAssertFalse(rec.ok); XCTAssertEqual(base.called, 0)
    XCTAssertTrue(rec.policy?.contains("org-policy") == true, rec.policy ?? "")
  }
}
