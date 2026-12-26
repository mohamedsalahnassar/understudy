// `understudy setup`: from an installed program to an agent that can explore and run, with one command in the project.
// Safe to run again: it renews what it wrote itself and leaves everything else as it is.
import ArgumentParser
import DeviceKit
import Engine
import Foundation
import ModelKit
import UnderstudyCore

struct SetupCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "setup", abstract: "Get this Mac and this project ready: devices, test helper, skills, and the tools for your coding agent.",
    discussion: "Writes into the project: the skills, .mcp.json (Claude Code) and .codex/config.toml (Codex). Run it again after an update.")

  enum Agent: String, CaseIterable, ExpressibleByArgument { case claude, codex }

  @OptionGroup var project: ProjectOptions
  @Option(help: ArgumentHelp("The build to test: a simulator .app or an .apk. On iOS it makes a clean start clean.", valueName: "path")) var app: String?
  @Option(name: .customLong("agent"), help: "claude or codex (repeatable). Default: the ones installed on this Mac.") var agents: [Agent] = []
  @Flag(inversion: .prefixedNo, help: "Let the agent open your app and look at it. What is on its screens then goes to the agent's model. Default: ask.") var explore: Bool?
  @Flag(help: "Only the project's files; don't check or prepare this Mac.") var filesOnly = false

  @Flag(help: "Only install the models for the policy `local`: a download of 3.6 GB, and 4.4 GB on the disk.") var models = false

  func run() async throws {
    if models { return try installModels() }
    let root = project.root
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isFolder), isFolder.boolValue else { throw ValidationError("--project: \(root.path) is not a folder") }
    if let app, !FileManager.default.fileExists(atPath: absolute(app).path) { throw ValidationError("--app: \(absolute(app).path) does not exist") }

    let ready = filesOnly ? true : await prepareMac()

    say("\nProject \(root.path)")
    guard let skills = ProjectSetup.skillsFolder() else { throw UnderstudyError("setup", "the skills are missing from this installation") }
    var chosen = agents
    if chosen.isEmpty { chosen = Agent.allCases.filter { Shell.run("which", [$0.rawValue]).status == 0 } }
    if chosen.isEmpty { chosen = [.claude] }

    let mayExplore = explore ?? ask()
    let setup = ProjectSetup(root: root, command: ProjectSetup.command(), app: app.map { absolute($0) }, explore: mayExplore)
    for a in chosen {
      for line in try setup.copySkills(from: skills, into: a == .claude ? ".claude/skills" : ".agents/skills") { say(line) }
      say(try a == .claude ? setup.writeClaude() : setup.writeCodex())
    }
    say(mayExplore ? "✓ the agent may explore your app; run this again with --no-explore to take that back"
        : "! the agent can run tests but not explore the app; `\(Brand.cliName) setup --explore` allows it")

    say("\nNext")
    if !ready { say("  Fix what is marked above, then run this command again.") }
    let names = chosen.map { $0 == .claude ? "Claude Code" : "Codex" }.joined(separator: " or ")
    say("  Start \(names) in this folder (again, if it is open) and type:")
    say("    " + (mayExplore ? "Explore \(ProjectSetup.appName(app.map { absolute($0) }) ?? "my app") and propose tests" : "Run the UI tests"))
    if !ready { throw ExitCode(1) }
  }

  /// scripts/setup-models.sh lies where the skills lie.
  private func installModels() throws {
    guard let base = ProjectSetup.skillsFolder()?.deletingLastPathComponent(),
          FileManager.default.fileExists(atPath: base.appendingPathComponent("scripts/setup-models.sh").path) else { throw UnderstudyError("setup", "the model script is missing from this installation") }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/zsh")
    p.arguments = [base.appendingPathComponent("scripts/setup-models.sh").path]
    p.environment = ProcessInfo.processInfo.environment.merging(["CLI": ProjectSetup.executable().path]) { $1 }
    try p.run(); p.waitUntilExit()
    if p.terminationStatus != 0 { throw ExitCode(p.terminationStatus) }
  }

  private func ask() -> Bool {
    guard isatty(STDIN_FILENO) != 0 else { return false }
    print("  May the agent open your app and look at it, to find test cases? What is on its screens then goes to the agent's model. [y/N] ", terminator: "")
    fflush(stdout)
    return ["y", "yes"].contains((readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased())
  }

  /// True when at least one platform can run.
  private func prepareMac() async -> Bool {
    say("This Mac")
    var ios = false, android = false
    let xcode = Shell.run("/usr/bin/xcodebuild", ["-version"], timeout: 60)
    if xcode.status == 0 {
      let found = ((try? await Factory.deviceProvider(for: .ios).listDevices()) ?? []).filter { $0.platform == .ios }
      let booted = found.filter { $0.state == "booted" }
      say("✓ \(xcode.stdout.split(separator: "\n").first ?? "Xcode")")
      if let d = booted.first ?? found.first {
        if booted.isEmpty { say("! no simulator is running; start one before a run: xcrun simctl boot \"\(d.name)\"") } else { say("✓ simulator \(d.name), iOS \(d.osVersion)") }
        if await IOSSimulatorProvider.helperState() != .ready { say("  preparing the iOS test helper, about half a minute…") }
        do { try await IOSSimulatorProvider.buildHelper(for: d.id); say("✓ iOS test helper"); ios = true } catch { say("✗ iOS test helper: \(error)") }
      } else { say("! no iOS simulator exists; add one in Xcode > Settings > Components") }
    } else { say("! Xcode is not ready (needed for iOS): \(xcode.stderr.split(separator: "\n").first ?? "xcodebuild did not answer")") }

    if let adb = Factory.adbPath {
      let found = (try? await Factory.deviceProvider(for: .android).listDevices()) ?? []
      let running = found.filter { $0.state == "booted" }
      android = true
      if let d = running.first { say("✓ Android emulator \(d.name)") }
      else if let d = found.first(where: { $0.state == "shutdown" }) { say("! no Android emulator is running; `run --platform android --device \(d.name)` starts it") }
      else { say("! adb is there (\(adb)), but no emulator is defined"); android = false }
    } else { say("! Android SDK not found; only needed for Android apps") }

    // macOS compiles its text recognition the first time a program uses it. That takes up to a minute: not in a test run.
    say("  preparing text recognition, up to a minute the first time…")
    do { try await Task.detached { try OCRAnchors.warmUp() }.value; say("✓ text recognition") } catch { say("! text recognition: \(error)") }
    if !ios && !android { say("✗ neither iOS nor Android is ready") }
    return ios || android
  }
}

/// What setup writes into a project.
struct ProjectSetup {
  let root: URL, command: String, app: URL?, explore: Bool
  static let server = Brand.cliName
  /// In every skill folder that setup made. Without it the folder is somebody's own.
  static let marker = ".installed-by-\(Brand.cliName)"

  // MARK: Skills

  /// Next to the program, or in the checkout it was built from.
  static func skillsFolder() -> URL? {
    var candidates = EngineEnv.value("SKILLS").map { [absolute($0)] } ?? []
    if let r = Bundle.main.resourceURL { candidates.append(r.appendingPathComponent("skills")) }
    var dir = executable().deletingLastPathComponent()
    while dir.path != "/" { candidates.append(dir.appendingPathComponent("skills")); dir = dir.deletingLastPathComponent() }
    return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("understudy-explore/SKILL.md").path) }
  }

  func copySkills(from source: URL, into folder: String) throws -> [String] {
    let fm = FileManager.default, target = root.appendingPathComponent(folder)
    try fm.createDirectory(at: target, withIntermediateDirectories: true)
    var lines: [String] = []
    for s in try fm.contentsOfDirectory(at: source, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path })
    where fm.fileExists(atPath: s.appendingPathComponent("SKILL.md").path) {
      let name = s.lastPathComponent, to = target.appendingPathComponent(name)
      if fm.fileExists(atPath: to.path) {
        guard fm.fileExists(atPath: to.appendingPathComponent(Self.marker).path) else { lines.append("! \(folder)/\(name) is not from setup; left as it is"); continue }
        try fm.removeItem(at: to)
      }
      try fm.copyItem(at: s, to: to)
      try Data((Brand.version + "\n").utf8).write(to: to.appendingPathComponent(Self.marker))
      lines.append("✓ \(folder)/\(name)")
    }
    return lines
  }

  // MARK: The agents' settings

  /// The plain name when it starts this program, so that the file can be shared; else the full path.
  static func command() -> String {
    if let launcher = EngineEnv.value("LAUNCHER"), Shell.run("which", [Brand.cliName]).stdout.trimmingCharacters(in: .whitespacesAndNewlines) == launcher { return Brand.cliName }
    return EngineEnv.value("LAUNCHER") ?? executable().path
  }
  static func executable() -> URL { (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath() }

  private var appPath: String? {
    guard let p = app?.standardizedFileURL.path else { return nil }
    let r = root.standardizedFileURL.path + "/"
    return p.hasPrefix(r) ? String(p.dropFirst(r.count)) : p
  }

  /// `app` stays as it was when this call names none.
  func writeClaude() throws -> String {
    let file = root.appendingPathComponent(".mcp.json")
    var top: [String: Any] = [:]
    if let d = try? Data(contentsOf: file) {
      guard let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw UnderstudyError("setup", ".mcp.json is not valid JSON; correct it and run setup again") }
      top = o
    }
    var servers = top["mcpServers"] as? [String: Any] ?? [:]
    let old = (servers[Self.server] as? [String: Any])?["env"] as? [String: Any]
    var mine: [String: Any] = ["command": command, "args": ["mcp"] + (explore ? ["--explore"] : []) + ["--project", "${CLAUDE_PROJECT_DIR:-.}"]]
    var env = old ?? [:]
    if let appPath { env[EngineEnv.name("APP_UNDER_TEST")] = appPath }
    if !env.isEmpty { mine["env"] = env }
    servers[Self.server] = mine
    top["mcpServers"] = servers
    try (JSONSerialization.data(withJSONObject: top, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data("\n".utf8)).write(to: file, options: .atomic)
    return "✓ .mcp.json: the tools for Claude Code"
  }

  func writeCodex() throws -> String {
    let file = root.appendingPathComponent(".codex/config.toml"), key = EngineEnv.name("APP_UNDER_TEST")
    var lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").components(separatedBy: "\n")
    while lines.last?.isEmpty == true { lines.removeLast() }
    var env = appPath.map { "env = { \(key) = \(Self.toml($0)) }" }
    if let from = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "[mcp_servers.\(Self.server)]" }) {
      let to = lines[(from + 1)...].firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
      if env == nil { env = lines[from..<to].first { $0.hasPrefix("env = ") } }
      lines.removeSubrange(from..<to)
      while lines.last?.isEmpty == true { lines.removeLast() }
    }
    if !lines.isEmpty { lines.append("") }
    lines += ["[mcp_servers.\(Self.server)]", "command = \(Self.toml(command))",
              "args = [\((["mcp"] + (explore ? ["--explore"] : []) + ["--project", root.standardizedFileURL.path]).map(Self.toml).joined(separator: ", "))]",
              "tool_timeout_sec = 1800"] + (env.map { [$0] } ?? [])
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: file, options: .atomic)
    return "✓ .codex/config.toml: the tools for Codex, once you trust this folder there"
  }

  private static func toml(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

  /// "Shop (com.example.shop)" for a simulator build.
  static func appName(_ app: URL?) -> String? {
    guard let app else { return nil }
    guard let d = try? Data(contentsOf: app.appendingPathComponent("Info.plist")),
          let p = try? PropertyListSerialization.propertyList(from: d, format: nil) as? [String: Any], let id = p["CFBundleIdentifier"] as? String else { return app.lastPathComponent }
    return "\(id) on iOS"
  }
}
