// The tools the server offers. Files are read in this process; anything that touches a device, the app bundle or a
// model goes through the command line.
import Engine
import Foundation
import PlaybookKit
import UnderstudyCore

public struct Toolbox: Sendable {
  public static let instructions = """
    Runs UI tests ("playbooks", \(Brand.playbookExtension) files in plain Gherkin) on an iOS simulator or Android emulator. \
    Use validate_playbook after editing one, then run_playbook. Status `failed` means that the app did not do what the \
    playbook expects; `error` means that the run could not be judged (device, model): call doctor then. \
    `skipped` with a `blocked` object means a prerequisite or the backend stopped the run before the app could be judged. \
    Never change an expected result only to make a run pass. One run at a time.
    """

  let root: URL                 // real path
  let policies: [ModelPolicy]
  let command: CommandLineTool
  let runArguments: [String]
  private let busy = Busy()
  private let desk: ExploreDesk?

  /// - policies: what a client may ask for. `frontier` and `auto` send screens to OpenAI or Anthropic, so that is the user's choice, not the agent's.
  /// - runArguments: added to every run.
  /// - explore: offers the tools with which the agent itself explores an app; screens then go to its model. `openPage` shows the review page.
  public init(project: URL, policies: [ModelPolicy], command: CommandLineTool, runArguments: [String] = [], explore: Bool = false,
              openPage: @escaping @Sendable (String) -> Void = { _ in }) {
    root = Self.real(project) ?? project
    desk = explore ? ExploreDesk(project: root, openPage: openPage) : nil
    self.policies = policies; self.command = command; self.runArguments = runArguments
  }

  private var runs: URL { root.appendingPathComponent(Brand.workDirName).appendingPathComponent("runs") }

  // MARK: Catalogue

  public var tools: [Tool] {
    func text(_ d: String, oneOf: [String]? = nil) -> JSONValue {
      var s: [String: JSONValue] = ["type": "string", "description": .string(d)]
      if let oneOf { s["enum"] = .array(oneOf.map { .string($0) }) }
      return .object(s)
    }
    func tool(_ name: String, _ title: String, _ description: String, _ properties: [String: JSONValue] = [:], required: [String] = [],
              readOnly: Bool = true, destructive: Bool = false, _ call: @escaping @Sendable (JSONValue, @escaping Tool.Progress) async throws -> JSONValue) -> Tool {
      Tool(name: name, title: title, description: description, properties: properties, required: required, readOnly: readOnly, destructive: destructive) {
        ToolResult(try await call($0, $1))
      }
    }
    let platforms = ["ios", "android"]
    let closed = policies.contains(.frontier) ? "frontier and auto can send screenshots to OpenAI or Anthropic: use them only if the user asked for that."
      : "The policies that send screenshots to OpenAI or Anthropic are switched off for this server."
    return [
      tool("list_playbooks", "List playbooks", "Lists the playbooks of the project with id, title, platforms, scenarios and whether each is valid.",
           ["folder": text("Only below this folder (relative to the project).")]) { a, _ in try listPlaybooks(a) },
      tool("validate_playbook", "Validate a playbook", "Checks one playbook without running it: syntax, ids, placeholders, and that each scenario asserts something.",
           ["path": text("The playbook, relative to the project.")], required: ["path"]) { a, _ in try validate(a) },
      tool("run_playbook", "Run a playbook", """
        Runs one playbook on a device and waits for the verdict, often a minute or more. Returns the status, every step and the paths of the reports. \
        It drives the simulator or emulator visibly and may reset the data of the app under test.
        """,
           ["path": text("The playbook, relative to the project."),
            "platform": text("Default: the playbook's first platform.", oneOf: platforms),
            "device": text("Device id or name. Default: the first booted device."),
            "policy": text("Which models may run. offline: none. local (default): models on this Mac. \(closed)", oneOf: policies.map(\.rawValue)),
            "scenario": text("Only scenarios whose name contains this text."),
            "assume": .object(["type": "array", "items": .object(["type": "string"]), "description": "Prerequisites to treat as already true, e.g. [\"logged-in\"]: the planner neither probes nor satisfies them. Use it when the run starts from a known state."])],
           required: ["path"], readOnly: false, destructive: true) { a, progress in try await runPlaybook(a, progress) },
      tool("affected_playbooks", "Playbooks a change may touch", """
        Compares the working folder with the main branch and lists the playbooks the change may touch, with reasons and the steps likely to fail; \
        changed app files that no playbook answers for; new texts no playbook names; and every check that was added to or removed from a playbook. \
        `fallback` means that the risk is unknown, not that there is none: app code changed and no playbook matches it, or part of it. Run the playbooks it names as well. \
        Call it before you say that a change to the app is done. It is a list to start from: you know what you changed.
        """,
           ["base": text("Branch or commit to compare with. Default: where this branch left the main branch.")]) { a, _ in try affected(a) },
      tool("prove_playbook", "Prove a playbook", """
        Tests the test: it must pass twice from a clean start without a model, and it must fail when its last action is left out. \
        Use it on every playbook you wrote or whose checks you changed. `proven` false with canFail `no` means that the test would pass although the app is broken: \
        give it a better check. `checks` looks at each check on its own: `already` was true before the steps in front of it, so it says nothing about them; \
        `start` is about the starting point; `absent` is a text no screen showed, so look at its spelling; `unknown` could not be told from the screens. \
        Improve an `already` check unless it is meant that way. Takes about three runs. It drives the simulator or emulator and may reset the data of the app under test.
        """,
           ["path": text("The playbook, relative to the project."),
            "platform": text("Default: the playbook's first platform.", oneOf: platforms),
            "device": text("Device id or name. Default: the first booted device."),
            "scenario": text("Only scenarios whose name contains this text.")],
           required: ["path"], readOnly: false, destructive: true) { a, _ in try await prove(a) },
      tool("get_run", "Get a run", "Returns the result of an earlier run: status, every step and the paths of the reports.",
           ["id": text("The run id, from run_playbook or list_runs.")], required: ["id"]) { a, _ in try getRun(a) },
      tool("list_runs", "List runs", "Lists earlier runs of the project, newest first.",
           ["limit": ["type": "integer", "description": "How many (default 20).", "minimum": 1, "maximum": 200]]) { a, _ in listRuns(a) },
      tool("list_proposals", "List proposals", "Lists changes that runs suggested and that wait for a human. Only a person can accept or reject them.",
           ["state": text("Default: pending.", oneOf: ["pending", "accepted", "rejected", "all"])]) { a, _ in try listProposals(a) },
      tool("import_tests", "Import tests", """
        Writes draft playbooks from an existing test suite. Drafts are not finished tests: resolve every TODO(import) note, remove the tag @\(ImportTodos.tag), then validate and run. \
        Existing files are never replaced.
        """,
           ["format": text("cucumber takes one .feature file, the others a file or the folder of the suite.", oneOf: ["cucumber", "wdio", "maestro", "xcuitest"]),
            "path": text("The tests, relative to the project."),
            "output": text("Folder for the drafts, relative to the project (default: playbooks/drafts)."),
            "ios": text("iOS bundle id of the app under test."), "android": text("Android package of the app under test."),
            "platform": text("Which branch to follow where the tests differ by platform (not for cucumber).", oneOf: platforms),
            "steps": text("cucumber: folder with the step definitions."),
            "app_source": text("wdio: React Native source of the app."),
            "sources": ["type": "array", "items": ["type": "string"], "description": "xcuitest: more Swift files or folders the tests use."]],
           required: ["format", "path"], readOnly: false) { a, _ in try await importTests(a) },
      tool("doctor", "Check this Mac", "Checks whether this Mac can run playbooks: Xcode, booted devices, models. Says what to fix.") { _, _ in try await doctor() },
    ] + (desk.map(exploreTools) ?? [])
  }

  // MARK: Proposals

  private func listProposals(_ a: JSONValue) throws -> JSONValue {
    let state = a["state"]?.string ?? "pending"
    let found = ProposalStore(root: root.appendingPathComponent(Brand.workDirName)).list(state: ReviewState(rawValue: state))
    return ["proposals": .array(found.map { p in
      var o: [String: JSONValue] = ["id": .string(p.id), "state": .string(p.state.rawValue), "kind": .string(p.kind.rawValue),
                                    "summary": .string(p.summary), "playbook": .string(p.playbookPath), "scenario": .string(p.scenario),
                                    "step": .string(p.stepText), "run": .string(p.runId)]
      if let b = p.before { o["before"] = .string(b) }
      if let v = p.after { o["after"] = .string(v) }
      if let e = p.playbookEdit { o["playbook_edit"] = .string(e) }
      return .object(o)
    })]
  }

  // MARK: Playbooks

  private func listPlaybooks(_ a: JSONValue) throws -> JSONValue {
    let folder = try a["folder"]?.string.map(existing) ?? root
    let skipped: Set = ["node_modules", "Pods", "DerivedData"]
    var found: [URL] = []
    let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
    while let u = e?.nextObject() as? URL {
      if skipped.contains(u.lastPathComponent) { e?.skipDescendants() }
      else if u.lastPathComponent.hasSuffix(Brand.playbookExtension) { found.append(u) }
    }
    return ["playbooks": .array(found.sorted { $0.path < $1.path }.map { describe($0, steps: false) })]
  }

  private func validate(_ a: JSONValue) throws -> JSONValue { describe(try playbook(a), steps: true) }

  private func describe(_ url: URL, steps: Bool) -> JSONValue {
    var out: [String: JSONValue] = ["path": .string(relative(url))]
    do {
      let p = try PlaybookParser.parse(fileAt: url), errors = RunSession.problems(p)
      out["id"] = .string(p.meta.id)
      out["title"] = .string(p.meta.title ?? p.featureName)
      out["platforms"] = .array(p.meta.platforms.map { .string($0.rawValue) })
      out["tags"] = .array(p.meta.tags.map { .string($0) })
      out["scenarios"] = .array(p.scenarios.map { steps ? ["name": .string($0.name), "steps": .int($0.steps.count)] : .string($0.name) })
      out["valid"] = .bool(errors.isEmpty)
      out["proof"] = .string(Prover.standing(of: p, workDir: root.appendingPathComponent(Brand.workDirName)).rawValue)
      if !errors.isEmpty { out["errors"] = .array(errors.map { .string($0) }) }
      if let draft = ImportTodos.problem(in: p) { out["warnings"] = [.string(draft)] }
    } catch { out["valid"] = false; out["errors"] = [.string("\(error)")] }
    return .object(out)
  }

  private func playbook(_ a: JSONValue) throws -> URL {
    let u = try existing(a["path"]?.string ?? "")
    guard u.lastPathComponent.hasSuffix(Brand.playbookExtension) else { throw UnderstudyError("file", "\(relative(u)) is not a \(Brand.playbookExtension) file") }
    return u
  }

  // MARK: Changes to the app

  private func affected(_ a: JSONValue) throws -> JSONValue {
    let i = try ImpactFinder.run(root: root, base: a["base"]?.string)
    return try JSONValue.parse(EngineJSON.encoder().encode(i))
  }

  private func prove(_ a: JSONValue) async throws -> JSONValue {
    let url = try playbook(a)
    _ = try RunSession.loadPlaybook(url.path, strict: true)
    guard busy.take() else { throw UnderstudyError("busy", "another run of this server is still going on; wait for it, or cancel it") }
    defer { busy.release() }
    var args = ["prove", url.path, "--json", "--project=\(root.path)"]
    for key in ["platform", "device", "scenario"] { if let v = a[key]?.string { args.append("--\(key)=\(v)") } }
    await desk?.release()
    let out = try await command.run(args) { _ in }
    guard let v = out.stdout.lazy.compactMap({ try? JSONValue.parse(Data($0.utf8)) }).last(where: { $0["proven"] != nil }) else {
      throw UnderstudyError("prove", out.stderr.isEmpty ? "no answer (exit code \(out.status))" : out.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    return v
  }

  // MARK: Runs

  private func runPlaybook(_ a: JSONValue, _ progress: @escaping Tool.Progress) async throws -> JSONValue {
    let url = try playbook(a)
    let p = try RunSession.loadPlaybook(url.path)
    let filter = a["scenario"]?.string
    let total = p.scenarios.filter { s in filter.map { s.name.localizedCaseInsensitiveContains($0) } ?? true }.reduce(0) { $0 + $1.steps.count }
    guard busy.take() else { throw UnderstudyError("busy", "another run of this server is still going on; wait for it, or cancel it") }
    defer { busy.release() }

    // Written as one word each, so that a value can never be read as an option.
    var args = ["run", url.path, "--json", "--project=\(root.path)", "--policy=\(a["policy"]?.string ?? ModelPolicy.local.rawValue)"] + runArguments
    for key in ["platform", "device", "scenario"] { if let v = a[key]?.string { args.append("--\(key)=\(v)") } }
    for fact in a["assume"]?.array?.compactMap(\.string) ?? [] { args.append("--assume=\(fact)") }
    let watch = RunWatch(total: total, progress: progress)
    await desk?.release()
    let out = try await command.run(args) { watch.line($0) }
    guard let dir = watch.runDir.map({ URL(fileURLWithPath: $0) }), let r = try? EngineJSON.loadResult(runDir: dir) else {
      throw UnderstudyError("run", watch.error ?? (out.stderr.isEmpty ? "the run ended with exit code \(out.status) and no result" : out.stderr.trimmingCharacters(in: .whitespacesAndNewlines)))
    }
    return describe(r, dir)
  }

  private func getRun(_ a: JSONValue) throws -> JSONValue {
    let id = a["id"]?.string ?? ""
    guard safeFileName(id) == id else { throw UnderstudyError("run", "\"\(id)\" is not a run id") }
    let dir = runs.appendingPathComponent(id)
    guard FileManager.default.fileExists(atPath: dir.path) else { throw UnderstudyError("run", "no run \(id); list_runs shows what there is") }
    guard let r = try? EngineJSON.loadResult(runDir: dir) else { return ["id": .string(id), "status": "unfinished", "folder": .string(dir.path)] }
    return describe(r, dir)
  }

  private func listRuns(_ a: JSONValue) -> JSONValue {
    let all = ((try? FileManager.default.contentsOfDirectory(at: runs, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? [])
      .filter(\.hasDirectoryPath).sorted { $0.lastPathComponent > $1.lastPathComponent }       // ids start with the time
    return ["runs": .array(all.prefix(a["limit"]?.int ?? 20).map { dir in
      guard let r = try? EngineJSON.loadResult(runDir: dir) else { return ["id": .string(dir.lastPathComponent), "status": "unfinished"] }
      return .object(headline(r))
    }), "total": .int(all.count)]
  }

  private func headline(_ r: RunResult) -> [String: JSONValue] {
    ["id": .string(r.runId), "status": .string(r.status.rawValue), "playbook": .string(relative(URL(fileURLWithPath: r.playbookPath))),
     "startedAt": .string(ISO8601DateFormatter().string(from: r.startedAt)), "durationMs": .int(Int(r.durationMs)), "policy": .string(r.modelPolicy),
     "device": .string("\(r.device.name) (\(r.device.platform.rawValue) \(r.device.osVersion))"),
     "scenariosPassed": .int(r.scenarios.filter { $0.status == .passed }.count), "scenarios": .int(r.scenarios.count),
     "modelCalls": .int(r.modelCalls), "memoryHits": .int(r.memoryHits)]
  }

  private func describe(_ r: RunResult, _ folder: URL) -> JSONValue {
    let dir = Self.real(folder) ?? folder
    var out = headline(r)
    out["scenarios"] = .array(r.scenarios.map { s in
      ["name": .string(s.name), "status": .string(s.status.rawValue), "steps": .array(s.steps.map { step in
        var o: [String: JSONValue] = ["index": .int(step.index), "step": .string("\(step.keyword) \(step.text)"), "line": .int(step.line),
                                      "status": .string(step.status.rawValue), "durationMs": .int(Int(step.durationMs))]
        if let l = step.lane { o["lane"] = .string(l.rawValue) }
        if let m = step.message { o["message"] = .string(m) }
        if step.deviation != .none { o["deviation"] = .string(step.deviation.rawValue) }
        if let calls = step.toolCalls, let last = calls.last {
          o["tool"] = .string(last.tool); o["toolCalls"] = .int(calls.count)
          if !last.ok { o["toolError"] = .string(last.error ?? last.policy ?? "failed") }
        }
        // Only where it helps: an agent looks at a screen when something went wrong.
        if step.status == .failed || step.status == .error, let shot = step.screenshotPath { o["screenshot"] = .string(dir.appendingPathComponent(shot).path) }
        if let crash = step.crashReportPath { o["crashReport"] = .string(dir.appendingPathComponent(crash).path) }
        return .object(o)
      })]
    })
    if let w = r.warnings, !w.isEmpty { out["warnings"] = .array(w.map { .string($0) }) }
    if let b = r.blocked {
      var o: [String: JSONValue] = ["kind": .string(b.kind.rawValue), "message": .string(b.message)]
      if let p = b.predicate { o["predicate"] = .string(p) }
      if let t = b.tool { o["tool"] = .string(t) }
      out["blocked"] = .object(o)
    }
    if let p = r.plan, !p.items.isEmpty {
      out["plan"] = .array(p.items.map { i in
        var o: [String: JSONValue] = ["predicate": .string(i.predicate.raw), "strategy": .string(i.strategy.rawValue), "detail": .string(i.detail)]
        if let s = i.satisfied { o["satisfied"] = .bool(s) }
        if let e = i.error { o["error"] = .string(e) }
        return .object(o)
      })
    }
    func file(_ name: String) -> JSONValue { .string(dir.appendingPathComponent(name).path) }
    out["reports"] = ["folder": .string(dir.path), "html": file("report.html"), "junit": file("junit.xml"), "ctrf": file("ctrf.json"), "summary": file("summary.md")]
    return .object(out)
  }

  // MARK: Import and doctor

  private func importTests(_ a: JSONValue) async throws -> JSONValue {
    let format = a["format"]?.string ?? "", source = try existing(a["path"]?.string ?? "")
    let out = try inside(a["output"]?.string ?? "playbooks/drafts")
    var args = ["import", format, source.path, "--output=\(out.path)"]
    let only = ["cucumber": ["steps"], "wdio": ["app_source", "platform"], "maestro": ["platform"], "xcuitest": ["sources", "platform"]][format] ?? []
    for key in ["steps", "app_source", "sources", "platform"] where a[key] != nil && !only.contains(key) {
      throw UnderstudyError("import", "`\(key)` does not apply to the format \(format)")
    }
    for key in ["ios", "android", "platform"] { if let v = a[key]?.string { args.append("--\(key)=\(v)") } }
    if let v = a["steps"]?.string { args.append("--steps=\(try existing(v).path)") }
    if let v = a["app_source"]?.string { args.append("--app-source=\(try existing(v).path)") }
    for v in a["sources"]?.array?.compactMap(\.string) ?? [] { args.append("--sources=\(try existing(v).path)") }

    let stem = source.lastPathComponent.replacingOccurrences(of: #"\.feature(\.md)?$"#, with: "", options: .regularExpression)
    let draft = out.appendingPathComponent(stem + Brand.playbookExtension), coverage = out.appendingPathComponent(stem + ".coverage.json")
    if format == "cucumber", let taken = [draft, coverage].first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
      throw UnderstudyError("import", "\(relative(taken)) is already there; choose another output folder")
    }
    let r = try await command.run(args) { _ in }
    guard r.status == 0 else {
      let why = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
      throw UnderstudyError("import", why.replacingOccurrences(of: #"^Error: (\[[a-z.-]+\] )?"#, with: "", options: .regularExpression))
    }

    if format == "cucumber" {
      let i = try EngineJSON.decoder().decode(ImportResult.self, from: Data(contentsOf: coverage))
      return ["drafts": [describe(draft, steps: false)], "coverage": .string(relative(coverage)),
              "stepsWithDefinition": .int(i.coverage.filter(\.matched).count), "steps": .int(i.coverage.count), "warnings": .array(i.warnings.map { .string($0) })]
    }
    let s = try EngineJSON.decoder().decode(SuiteImport.self, from: Data(contentsOf: out.appendingPathComponent("import-coverage.json")))
    return ["drafts": .array(s.playbooks.map { describe(out.appendingPathComponent($0.name + Brand.playbookExtension), steps: false) }),
            "summary": .string(s.summary), "report": .string(relative(out.appendingPathComponent("IMPORT_REPORT.md"))),
            "coverage": .string(relative(out.appendingPathComponent("import-coverage.json"))),
            "warnings": .array((s.failedFiles + s.warnings).map { .string($0) })]
  }

  private func doctor() async throws -> JSONValue {
    let r = try await command.run(["doctor", "--json", "--project=\(root.path)"]) { _ in }
    guard let v = r.stdout.lazy.compactMap({ try? JSONValue.parse(Data($0.utf8)) }).first(where: { $0["ready"] != nil }) else {
      throw UnderstudyError("doctor", r.stderr.isEmpty ? "no answer (exit code \(r.status))" : r.stderr)
    }
    return v
  }

  // MARK: Paths: everything stays inside the project

  private static func real(_ u: URL) -> URL? {
    guard let p = realpath(u.path, nil) else { return nil }
    defer { free(p) }
    return URL(fileURLWithPath: String(cString: p))
  }

  private func existing(_ path: String) throws -> URL {
    let u = try inside(path)
    guard FileManager.default.fileExists(atPath: u.path) else { throw UnderstudyError("file", "\(path) does not exist in \(root.path)") }
    return u
  }

  /// The real path, which may not exist yet. Links are followed before the check.
  func inside(_ path: String) throws -> URL {
    guard !path.isEmpty else { throw UnderstudyError("file", "the path is empty") }
    var known = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: root.path, isDirectory: true)).standardizedFileURL
    var rest: [String] = []
    while Self.real(known) == nil, known.path != "/" { rest.insert(known.lastPathComponent, at: 0); known.deleteLastPathComponent() }
    let u = rest.reduce(Self.real(known) ?? known) { $0.appendingPathComponent($1) }
    guard u.path == root.path || u.path.hasPrefix(root.path == "/" ? "/" : root.path + "/") else {
      throw UnderstudyError("file", "\(path) is outside the project \(root.path)")
    }
    return u
  }

  private func relative(_ url: URL) -> String {
    let u = Self.real(url) ?? url
    return u.path.hasPrefix(root.path + "/") ? String(u.path.dropFirst(root.path.count + 1)) : u.path
  }
}

private final class Busy: @unchecked Sendable {
  private let lock = NSLock(); private var taken = false
  func take() -> Bool { lock.withLock { if taken { return false }; taken = true; return true } }
  func release() { lock.withLock { taken = false } }
}

/// Follows the JSON lines of `run --json`.
private final class RunWatch: @unchecked Sendable {
  private let lock = NSLock(), total: Int, progress: Tool.Progress
  private var done = 0, dir: String?, message: String?
  init(total: Int, progress: @escaping Tool.Progress) { self.total = total; self.progress = progress }
  var runDir: String? { lock.withLock { dir } }
  var error: String? { lock.withLock { message } }

  func line(_ l: String) {
    if let event = try? EngineJSON.decoder().decode(RunEvent.self, from: Data(l.utf8)) {
      switch event {
      case let .runStarted(_, d, _): lock.withLock { dir = d }
      case let .stepFinished(s):
        let n = lock.withLock { done += 1; return done }
        progress(n, max(total, n), EventFormat.step(s))
      default: break
      }
    } else if let e = (try? JSONValue.parse(Data(l.utf8)))?["summary"]?["error"]?.string { lock.withLock { message = e } }
  }
}
