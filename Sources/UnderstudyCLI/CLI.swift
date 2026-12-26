// The command line. Everything runs in this process.
import ArgumentParser
import Engine
import Foundation
import GovernanceKit
import PlaybookKit
import ReportKit
import UnderstudyCore

@main
struct RootCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: Brand.cliName, abstract: Brand.tagline, version: Brand.version,
    subcommands: [SetupCommand.self, RunCommand.self, ProveCommand.self, AffectedCommand.self, ValidateCommand.self, ConvertCommand.self, ImportCommand.self, DevicesCommand.self,
                  DoctorCommand.self, MemoryCommand.self, ReportCommand.self, MCPCommand.self, MapCommand.self, ProposalsCommand.self, ReviewCommand.self,
                  ToolsCommand.self, DiscoverCommand.self, AuditCommand.self, VerifyCommand.self, PolicyCommand.self, AttestCommand.self])
}

struct ProjectOptions: ParsableArguments {
  @Option(help: ArgumentHelp("Project folder; \(Brand.workDirName)/ lives under it.", valueName: "dir")) var project = "."

  var root: URL { absolute(project) }
  var runs: URL { root.appendingPathComponent(Brand.workDirName).appendingPathComponent("runs") }
  var memory: URL { root.appendingPathComponent(Brand.workDirName).appendingPathComponent("memory") }
}

extension ModelPolicy: ExpressibleByArgument {}
extension Platform: ExpressibleByArgument {}

func absolute(_ path: String) -> URL {
  URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
}
func warn(_ s: String) { fputs(s + "\n", stderr) }      // unlike FileHandle, survives a closed pipe
func say(_ s: String) { print(s); fflush(stdout) }
func read(_ path: String) throws -> String {
  do { return try String(contentsOf: absolute(path), encoding: .utf8) } catch {
    throw UnderstudyError("file", "cannot read \(path): \(error.localizedDescription)")
  }
}

// MARK: - Playbook files

struct ValidateCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "validate", abstract: "Check playbooks without running them.")
  @Argument(help: "Playbook files.") var files: [String]

  func run() async throws {
    var bad = 0
    for f in files {
      let errors: [String]
      do { errors = RunSession.problems(try PlaybookParser.parse(fileAt: absolute(f))) } catch { errors = ["\(error)"] }
      if errors.isEmpty { say("✓ \(f)") } else {
        bad += 1
        say("✗ \(f)")
        errors.forEach { say("    \($0)") }
      }
    }
    if bad > 0 { throw ExitCode(1) }
  }
}

struct ConvertCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "convert", abstract: "Convert .feature to \(Brand.playbookExtension), or back.")
  @Argument(help: "Input file.") var input: String
  @Option(name: .shortAndLong, help: "Output file (default: standard output).") var output: String?

  func run() async throws {
    let text = try read(input)
    let result: String
    if input.lowercased().hasSuffix(".md") { result = try PlaybookConverter.markdownToFeature(text) } else {
      // An empty id is derived from the feature's name.
      result = try PlaybookConverter.markdown(fromFeature: text, meta: PlaybookMeta(id: ""), fileName: absolute(input).lastPathComponent)
    }
    guard let output else { print(result, terminator: ""); return }
    try write(result, to: absolute(output))
    say("wrote \(output)")
  }
}

func write(_ text: String, to url: URL) throws {
  try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data(text.utf8).write(to: url, options: .atomic)
}

struct ImportCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "import", abstract: "Draft playbooks from an existing test suite.",
                                                  subcommands: [Cucumber.self, WDIO.self, Maestro.self, XCUITest.self])

  struct Cucumber: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Import a Cucumber feature, with what each step definition did.")
    @Argument(help: "The .feature file.") var feature: String
    @Option(help: "Folder with the step definitions (.ts/.js).") var steps: String?
    @Option(name: .shortAndLong, help: "Output folder.") var output = "."
    @Option(help: "iOS bundle id to put in the front-matter.") var ios: String?
    @Option(help: "Android package to put in the front-matter.") var android: String?

    func run() async throws {
      let url = absolute(feature)
      var app: [String: String] = [:], platforms: [Platform] = []
      if let ios { app["ios"] = ios; platforms.append(.ios) }
      if let android { app["android"] = android; platforms.append(.android) }
      let r = try CucumberImporter.importFeature(at: url, stepsDir: steps.map(absolute), meta: PlaybookMeta(id: "", app: app, platforms: platforms))
      let stem = url.lastPathComponent.replacingOccurrences(of: #"\.feature(\.md)?$"#, with: "", options: .regularExpression)
      let out = absolute(output)
      let draft = out.appendingPathComponent(stem + Brand.playbookExtension)
      let coverage = out.appendingPathComponent(stem + ".coverage.json")
      guard draft.path != url.path else { throw UnderstudyError("file", "the draft would overwrite its source; choose another -o") }
      try write(r.markdown, to: draft)
      try write(String(decoding: EngineJSON.encoder(pretty: true).encode(r), as: UTF8.self) + "\n", to: coverage)
      say("wrote \(draft.path)\nwrote \(coverage.path)")
      say("steps with a matching definition: \(r.coverage.filter(\.matched).count)/\(r.coverage.count)")
      r.warnings.forEach { warn("warning: \($0)") }
    }
  }
}

// MARK: - Memory and reports

struct MemoryCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "memory", abstract: "Inspect or forget what passing runs taught.",
                                                  subcommands: [Show.self, Clear.self, MemoryExportCommand.self, MemoryImportCommand.self, MemorySyncCommand.self])
  struct Show: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List the remembered steps of a playbook.")
    @Argument(help: "Playbook id (front-matter `id`).") var playbookId: String
    @OptionGroup var project: ProjectOptions
    func run() async throws {
      let m = DecisionMemory(root: project.memory, playbookId: playbookId)
      guard m.count > 0 else { say("no memory for \(playbookId) in \(project.memory.path)"); return }
      var scenario = ""
      for e in m.all {
        if e.scenario != scenario { scenario = e.scenario; say("Scenario: \(scenario)") }
        let what = e.actions?.map { "\($0.kind.rawValue) \($0.locator?.summary ?? $0.text ?? "")".trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
          ?? "check \(e.assertion?.kind.rawValue ?? "")\(e.needsApprovedScreen ? ", passes on the exact screen a judge approved" : "")"
        say("  \(e.step)  →  \(what)  [learned from \(e.learnedFrom.rawValue), \(e.hits) hits]")
      }
    }
  }
  struct Clear: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Forget a playbook; the next run learns it again.")
    @Argument(help: "Playbook id (front-matter `id`).") var playbookId: String
    @OptionGroup var project: ProjectOptions
    func run() async throws {
      say(try DecisionMemory.clear(root: project.memory, playbookId: playbookId) ? "cleared \(playbookId)" : "no memory for \(playbookId)")
    }
  }
}

struct ReportCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "report", abstract: "Render a run's reports again from its result.json, or one ISO/IEC/IEEE 29119-3 style report for a suite of runs.")
  @Argument(help: "Run folder. Not used with --suite.") var runDir: String?
  @Option(help: ArgumentHelp("A folder of run folders (for example .understudy/runs). With --report iso29119, writes iso29119-suite.pdf into it.", valueName: "dir")) var suite: String?
  @OptionGroup var reports: ReportOptions
  func validate() throws {
    _ = try reports.formats
    if suite == nil && runDir == nil { throw ValidationError("give a run folder, or --suite <dir of runs>") }
    if suite != nil && runDir != nil { throw ValidationError("give either a run folder or --suite, not both") }
    let formats = try reports.formats
    if suite != nil && !formats.contains(.iso29119) { throw ValidationError("--suite writes the iso29119 report: add --report iso29119") }
  }
  func run() async throws {
    if let suite {
      let dir = absolute(suite)
      try Roles.require(.readOnly, project: dir.deletingLastPathComponent().deletingLastPathComponent())   // <project>/<work dir>/runs
      let url = try ISO29119Report.writeSuite(loading: { try EngineJSON.loadResult(runDir: $0) }, suiteDir: dir)
      say(url.path)
      return
    }
    let dir = absolute(runDir!)
    try Roles.require(.readOnly, project: dir.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent())   // <project>/<work dir>/runs/<id>
    let result = try EngineJSON.loadResult(runDir: dir)
    if let e = reports.otlpEndpoint {                 // the policy is the run's own
      do { _ = try OTelExport.check(endpoint: e, policy: result.modelPolicy) } catch { throw ValidationError("\(error)") }
    }
    // A run with a manifest is sealed: new reports go to <run>/rerendered/ so the manifest keeps verifying.
    let out = RunEvidence.reportDirectory(for: dir)
    try ReportWriter.write(result, runDir: out, extra: try reports.formats)
    say(out.appendingPathComponent("report.html").path)
    if try reports.formats.contains(.iso29119) { say(out.appendingPathComponent(ISO29119.fileName).path) }
    if reports.otlpEndpoint != nil { PolicyCLI.attachLog(workDir: out) }   // the OTLP attempt, next to the new reports
    if !(await reports.post(result)) { throw ExitCode(2) }
  }
}

struct DevicesCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "devices",
                                                  abstract: "List iOS simulators, and Android devices and emulators if adb is installed.")
  @Flag(help: "Only booted devices.") var booted = false
  func run() async throws {
    let found = await Factory.listDevices()
    for p in found.problems { warn("\(p.platform.rawValue): \(p.message)") }
    let all = found.devices.filter { !booted || $0.state == "booted" }
    for d in all { say("\(d.id)  \(d.state.padding(toLength: 9, withPad: " ", startingAt: 0)) \(d.platform.rawValue) \(d.osVersion)  \(d.name)") }
    if all.isEmpty { say("no devices") }
    if found.devices.isEmpty, !found.problems.isEmpty { throw ExitCode(1) }
  }
}
