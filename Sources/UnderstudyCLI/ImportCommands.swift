// `import wdio|maestro|xcuitest`: whole suites to draft playbooks, a coverage file and IMPORT_REPORT.md.
import ArgumentParser
import Engine
import Foundation
import PlaybookKit
import UnderstudyCore

struct ImportOptions: ParsableArguments {
  @Argument(help: "A test file, or a folder with the suite.") var path: String
  @Option(name: .shortAndLong, help: "Output folder.") var output = "."
  @Option(help: "iOS bundle id to put in the front-matter.") var ios: String?
  @Option(help: "Android package to put in the front-matter.") var android: String?
  @Option(help: "Platform whose branches of the source to follow: ios or android.") var platform: Platform?
  @Flag(help: "Replace drafts and reports that are already in the output folder.") var force = false

  var target: ImportTarget { ImportTarget(ios: ios, android: android, platform: platform) }

  func write(_ r: SuiteImport) throws {
    let out = absolute(output)
    var files = r.playbooks.map { (out.appendingPathComponent($0.name + Brand.playbookExtension), $0.markdown) }
    files.append((out.appendingPathComponent("import-coverage.json"), String(decoding: try EngineJSON.encoder(pretty: true).encode(r), as: UTF8.self) + "\n"))
    files.append((out.appendingPathComponent("IMPORT_REPORT.md"), r.report()))
    if !force, let taken = files.first(where: { FileManager.default.fileExists(atPath: $0.0.path) }) {
      throw UnderstudyError("import", "\(taken.0.path) is already there; choose another -o, or add --force to replace it")
    }
    for (url, text) in files { try UnderstudyCLI.write(text, to: url) }
    for p in r.playbooks { say("\(p.problems.isEmpty ? "✓" : "!") \(p.name)\(Brand.playbookExtension)\(p.problems.isEmpty ? "" : "  (\(p.problems.count) to fix: see the report)")") }
    say(r.summary)
    say("wrote \(files.count) files to \(out.path) (start with IMPORT_REPORT.md)")
    r.failedFiles.forEach { warn("warning: \($0)") }
    r.warnings.forEach { warn("warning: \($0)") }
  }
}

extension ImportCommand {
  struct WDIO: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "wdio", abstract: "Import WebdriverIO / Appium specs (mocha, .ts or .js).")
    @OptionGroup var options: ImportOptions
    @Option(help: "Source folder of the app; test ids of buttons become the text they show.") var appSource: String?
    func run() async throws {
      try options.write(WDIOSpecImporter.importSuite(at: absolute(options.path), target: options.target, appSource: appSource.map(absolute)))
    }
  }
  struct Maestro: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "maestro", abstract: "Import Maestro flows (YAML); sub-flows are inlined.")
    @OptionGroup var options: ImportOptions
    @Option(help: ArgumentHelp("A flow's environment variable (repeatable).", valueName: "name=value")) var env: [String] = []
    func run() async throws {
      let env = try Dictionary(env.map(pair), uniquingKeysWith: { $1 })
      try options.write(MaestroImporter.importSuite(at: absolute(options.path), target: options.target, platformGiven: options.platform != nil, env: env))
    }
  }
  struct XCUITest: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "xcuitest", abstract: "Import XCUITest classes (Swift).")
    @OptionGroup var options: ImportOptions
    @Option(help: "More Swift sources the tests use, such as a file of accessibility identifiers (repeatable).") var sources: [String] = []
    func run() async throws {
      try options.write(XCUITestImporter.importSuite(at: absolute(options.path), target: options.target, sources: sources.map(absolute)))
    }
  }
}
