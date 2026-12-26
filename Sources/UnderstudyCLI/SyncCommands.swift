// `memory export | import | sync` and `review export`: sharing what runs learned with a team, and sending accepted changes to git.
import ArgumentParser
import Engine
import Foundation
import UnderstudyCore

struct ShareOptions: ParsableArguments {
  @Option(name: .customLong("redact"), help: ArgumentHelp("A value to remove wherever it occurs (repeatable). Variables whose names say token, password or secret are removed anyway.", valueName: "value"))
  var redact: [String] = []
  @Option(name: .customLong("redact-env"), help: ArgumentHelp("Name of an environment variable whose value is removed (repeatable).", valueName: "NAME"))
  var redactEnv: [String] = []

  var scrubber: ShareScrubber {
    let env = ProcessInfo.processInfo.environment
    return ShareScrubber(secretValues: redact + redactEnv.compactMap { env[$0] }, environment: env)
  }
}

func printExport(_ r: MemorySync.ExportReport) {
  say("exported: \(r.written) written, \(r.unchanged) unchanged, \(r.screens) screens, \(r.edges) moves")
  if r.keptNewer > 0 { say("  \(r.keptNewer) already in the folder from a later day: kept") }
  if r.masked > 0 { say("  \(r.masked) with some text masked") }
  if r.skippedTypedText > 0 { say("  \(r.skippedTypedText) skipped: they type text that is not data") }
  if r.skippedUnsafe > 0 { say("  \(r.skippedUnsafe) skipped: masking would change what they are found by") }
  if r.skippedUnproven > 0 { say("  \(r.skippedUnproven) skipped: retired or waiting to prove themselves again") }
}
func printImport(_ r: MemorySync.ImportReport) {
  say("imported: \(r.added) added, \(r.replaced) replaced, \(r.kept) kept, \(r.screens) screens, \(r.edges) moves")
  for i in r.invalid.prefix(10) { warn("  not read: \(i)") }
  if r.invalid.count > 10 { warn("  … and \(r.invalid.count - 10) more") }
}

struct MemoryExportCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "export", abstract: "Write memory and the App Map to a folder that git can merge.")
  @Option(help: "Folder to write into; existing files from a later day are kept.") var to: String
  @OptionGroup var share: ShareOptions
  @OptionGroup var project: ProjectOptions
  func run() async throws { printExport(try MemorySync.export(workDir: project.workDir, to: absolute(to), scrubber: share.scrubber)) }
}

struct MemoryImportCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "import", abstract: "Merge a shared folder into memory and the App Map.")
  @Option(help: "Folder written by `memory export`.") var from: String
  @OptionGroup var project: ProjectOptions
  func run() async throws {
    let r = try MemorySync.importShared(from: absolute(from), workDir: project.workDir)
    printImport(r)
    if !r.invalid.isEmpty { throw ExitCode(1) }
  }
}

struct MemorySyncCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "sync", abstract: "Share memory through a branch of a git repository: export, commit, rebase, import, push.")
  @Option(help: "Path or URL of the repository.") var repo: String
  @Option(help: "Branch that holds the shared memory.") var branch = "understudy-memory"
  @OptionGroup var share: ShareOptions
  @OptionGroup var project: ProjectOptions
  func run() async throws {
    PolicyCLI.attachLog(workDir: project.workDir)
    let r = try MemorySync.sync(workDir: project.workDir, repo: repo, branch: branch, scrubber: share.scrubber)
    printExport(r.export); printImport(r.imported)
    say("\(r.commits) commit\(r.commits == 1 ? "" : "s") on \(r.branch), \(r.pushed ? "pushed" : "not pushed")")
    if !r.imported.invalid.isEmpty { throw ExitCode(1) }
  }
}

struct ReviewCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "review", abstract: "Send what a person accepted to git.", subcommands: [Export.self])
  struct Export: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Accepted proposals and approved explored cases as playbook edits on a new branch, one commit each.")
    @Option(help: "The test repository (any folder inside it).") var repo: String
    @Option(help: "Name of the new branch.") var branch: String
    @Option(help: "Branch or commit to start from (default: HEAD of the repository).") var base: String?
    @Flag(help: "Push the branch to origin and run `gh pr create --draft` with the generated description.") var openPr = false
    @Flag(help: "Include items an earlier export already took.") var again = false
    @OptionGroup var project: ProjectOptions
    func run() async throws {
      PolicyCLI.attachLog(workDir: project.workDir)
      let r = try ReviewExport.run(project: project.root, workDir: project.workDir,
                                   options: ReviewExportOptions(repo: absolute(repo), branch: branch, base: base, openPR: openPr, again: again))
      if r.commits.isEmpty && r.notExported.isEmpty { say("nothing accepted to export"); return }
      for c in r.commits { say("\(c.commit)  \(c.subject)") }
      for n in r.notExported { say("not exported \(n.id): \(n.why)") }
      if let b = r.bodyPath { say("description: \(b.path)") }
      if r.commits.isEmpty { say("no branch created"); return }
      say(r.pushed ? "pushed \(r.branch)" : "branch \(r.branch) is local; push it, or run again with --open-pr")
      if let u = r.prURL { say(u) }
    }
  }
}
