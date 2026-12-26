import Engine
import Foundation
import Testing
import UnderstudyCore
@testable import UnderstudyMCP

@Suite struct ToolboxTests {
  let project: Project
  init() throws { project = try Project() }

  func call(_ name: String, _ arguments: JSONValue = [:], policies: [ModelPolicy] = [.offline, .local],
            progress: @escaping Tool.Progress = { _, _, _ in },
            command: @escaping @Sendable ([String], @escaping @Sendable (String) -> Void) async throws -> CommandOutput = { _, _ in
              throw UnderstudyError("test", "no command expected") }) async throws -> JSONValue {
    let t = try #require(Toolbox(project: project.url, policies: policies, command: CommandLineTool(run: command)).tools.first { $0.name == name })
    let problems = t.problems(with: arguments)
    guard problems.isEmpty else { throw UnderstudyError("arguments", problems.joined()) }
    return try await t.call(arguments, progress).value
  }
  func failure(_ body: () async throws -> JSONValue) async -> String { do { return "no error: \(try await body())" } catch { return "\(error)" } }
  let demo: JSONValue = "playbooks/demo.feature.md"

  @Test func listsAndValidates() async throws {
    try project.add("playbooks/broken.feature.md", "# Feature: x\n")
    try project.add("playbooks/draft.feature.md", playbookText.replacingOccurrences(of: "id: demo", with: "id: draft") + "\n<!-- # TODO(import): more -->\n")
    try project.add("node_modules/a.feature.md", playbookText)
    let all = try #require(try await call("list_playbooks")["playbooks"]?.array)
    #expect(all.map { $0["path"] } == ["playbooks/broken.feature.md", "playbooks/demo.feature.md", "playbooks/draft.feature.md"])
    #expect(all.map { $0["valid"] } == [false, true, true])
    #expect(all[1]["warnings"] == nil && all[2]["warnings"] != nil)
    let v = try await call("validate_playbook", ["path": demo])
    #expect(v["scenarios"] == [["name": "One", "steps": 2]])
  }

  @Test func oneStringServesAsAListOfOne() {
    let t = Tool(name: "t", title: "", description: "", properties: ["doubts": ["type": "array"], "title": ["type": "string"]], required: [], readOnly: true, destructive: false) { _, _ in fatalError() }
    #expect(t.withLists(["doubts": "not sure", "title": "x"]) == ["doubts": ["not sure"], "title": "x"])
    #expect(t.withLists(["doubts": ""]) == ["doubts": []])
    #expect(!t.problems(with: t.withLists(["doubts": 3])).isEmpty)
  }

  @Test func staysInsideTheProject() async throws {
    try FileManager.default.createSymbolicLink(at: project.url.appendingPathComponent("out"), withDestinationURL: URL(fileURLWithPath: "/etc"))
    for path in ["../x.feature.md", "/etc/hosts", "out/hosts", "playbooks/../../x", ""] {
      let e = await failure { try await call("validate_playbook", ["path": .string(path)]) }
      #expect(e.contains("outside the project") || e.contains("empty"), "\(path): \(e)")
    }
    #expect(await failure { try await call("import_tests", ["format": "wdio", "path": "playbooks", "output": "out/new"]) }.contains("outside"))
    for id in ["..", "../..", "a/b", ""] { #expect(await failure { try await call("get_run", ["id": .string(id)]) }.contains("not a run id")) }
  }

  @Test func theUserDecidesAboutFrontierModels() async throws {
    #expect(await failure { try await call("run_playbook", ["path": demo, "policy": "frontier"]) }.contains("one of: offline, local"))
    _ = await failure { try await call("run_playbook", ["path": demo, "policy": "frontier"], policies: ModelPolicy.allCases, command: { args, _ in
      #expect(args.contains("--policy=frontier"))
      return CommandOutput(status: 2, stdout: [], stderr: "")
    }) }
  }

  @Test func runsThroughTheCommandLine() async throws {
    let dir = project.url.appendingPathComponent("\(Brand.workDirName)/runs/20260101-000000-demo")
    let device = DeviceInfo(id: "1", name: "iPhone", platform: .ios, osVersion: "27", state: "booted")
    let steps = [StepResult(index: 1, keyword: "Given", text: "the app is launched", line: 11, status: .passed, lane: .heuristic),
                 StepResult(index: 2, keyword: "Then", text: "I should see \"Hello\"", line: 12, status: .failed, deviation: .assertionFailed,
                            message: "not on screen", screenshotPath: "steps/002.png")]
    let result = RunResult(runId: dir.lastPathComponent, tool: "t", playbookPath: project.url.path + "/playbooks/demo.feature.md", playbookId: "demo",
                           featureName: "Demo", device: device, modelPolicy: "local", startedAt: Date(), durationMs: 5, status: .failed,
                           scenarios: [ScenarioResult(name: "One", tags: [], status: .failed, steps: steps, durationMs: 5)], modelCalls: 0, memoryHits: 0)
    let seen = Wire()
    let r = try await call("run_playbook", ["path": demo, "device": "--in-process", "scenario": "One"], progress: { n, total, m in
      seen.write(JSONValue.array([.int(n), .int(total ?? 0), .string(m)]).line)
    }, command: { args, line in
      #expect(args.first == "run" && args[1].hasPrefix("/") && args.contains("--json") && args.contains("--policy=local"))
      #expect(args.contains("--device=--in-process") && !args.contains("--in-process"))      // a value never becomes an option
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try EngineJSON.encoder().encode(result).write(to: dir.appendingPathComponent("result.json"))
      for e in [RunEvent.runStarted(runId: "x", runDir: dir.path, device: device), .stepFinished(steps[0]), .stepFinished(steps[1])] {
        line(String(decoding: try EngineJSON.encoder().encode(e), as: UTF8.self))
      }
      return CommandOutput(status: 1, stdout: [], stderr: "")
    })
    #expect(r["status"] == "failed")
    #expect(r["scenarios"]?.array?.first?["steps"]?.array?.last?["message"] == "not on screen")
    #expect(r["scenarios"]?.array?.first?["steps"]?.array?.last?["screenshot"]?.string?.hasSuffix("steps/002.png") == true)
    #expect(seen.messages.map { $0.array?.prefix(2).map { $0 } } == [[1, 2], [2, 2]])
    #expect(try await call("get_run", ["id": .string(dir.lastPathComponent)]) == r)
    try FileManager.default.createDirectory(at: dir.deletingLastPathComponent().appendingPathComponent("20270101-000000-demo"), withIntermediateDirectories: true)
    let runs = try await call("list_runs", ["limit": 5])
    #expect(runs["runs"]?.array?.map { $0["status"] } == ["unfinished", "failed"])
  }

  @Test func aRunWithoutResultSaysWhy() async throws {
    let e = await failure { try await call("run_playbook", ["path": demo], command: { _, line in
      line(#"{"summary":{"exitCode":2,"error":"[no-device] no booted ios device","runs":[],"status":"error"}}"#)
      return CommandOutput(status: 2, stdout: [], stderr: "something else")
    }) }
    #expect(e.contains("no booted ios device"))
  }

  @Test func childProcessesAreReadAndInterrupted() async throws {
    let sh = CommandLineTool(executable: URL(fileURLWithPath: "/bin/sh"), directory: project.url)
    let lines = Wire()
    let r = try await sh.run(["-c", "echo 1; echo oops >&2; printf 2; exit 3"]) { lines.write(Data($0.utf8)) }
    #expect(r.status == 3 && r.stdout == ["1", "2"] && r.stderr == "oops\n" && lines.messages == [1, 2])
    let t0 = Date()
    let t = Task { try await sh.run(["-c", "trap 'echo stopped; exit 4' INT; echo up; while :; do sleep 0.05; done"]) { lines.write(JSONValue.string($0).line) } }
    while !lines.messages.contains("up"), Date().timeIntervalSince(t0) < 10 { try await Task.sleep(nanoseconds: 10_000_000) }
    t.cancel()
    let stopped = try await t.value
    #expect(stopped.status == 4 && stopped.stdout == ["up", "stopped"])
  }
}
