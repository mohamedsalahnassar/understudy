// `map` and `proposals`: what runs learned about the app, and the changes waiting for a person.
import ArgumentParser
import Engine
import Foundation
import UnderstudyCore

extension ProjectOptions {
  var workDir: URL { root.appendingPathComponent(Brand.workDirName) }
}

extension ReviewState: ExpressibleByArgument {}

private func printJSON(_ value: some Encodable) throws {
  say(String(decoding: try EngineJSON.encoder(pretty: true).encode(value), as: UTF8.self))
}

struct MapSelection: ParsableArguments {
  @OptionGroup var project: ProjectOptions
  @Option(help: "App id, when the project has maps of several apps.") var app: String?
  @Option(help: "ios or android.") var platform: Platform?

  func maps() -> [AppMap] {
    AppMapStore.maps(root: project.workDir).filter { (app == nil || $0.appId == app) && (platform == nil || $0.platform == platform) }
  }
}

struct MapCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "map", abstract: "The screens runs have seen, and the ways between them.",
                                                  subcommands: [Show.self, Route.self])
  struct Show: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List screens and moves.")
    @OptionGroup var selection: MapSelection
    @Flag(help: "Machine-readable output.") var json = false

    func run() async throws {
      let maps = selection.maps()
      if json { return try printJSON(maps) }
      if maps.isEmpty { say("no App Map yet in \(selection.project.workDir.path); runs build it"); return }
      for m in maps {
        say("\(m.appId) (\(m.platform.rawValue)): \(m.screens.count) screens, \(m.edges.count) moves")
        let names = Dictionary(m.screens.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        for s in m.screens { say("  \(s.id)  \(s.name)  [\(s.visits) visits]") }
        for e in m.edges { say("  \(names[e.from] ?? e.from) → \(names[e.to] ?? e.to): \(e.label) [\(e.count)×]") }
      }
    }
  }
  struct Route: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Shortest known way between two screens, by id or name.")
    @Argument var from: String
    @Argument var to: String
    @OptionGroup var selection: MapSelection

    func run() async throws {
      var missing: [String] = []
      for m in selection.maps() {
        guard let a = m.screen(named: from), let b = m.screen(named: to) else { continue }
        guard let route = m.route(from: a.id, to: b.id) else { missing.append("\(m.appId) (\(m.platform.rawValue))"); continue }
        say("\(m.appId) (\(m.platform.rawValue)): \(a.name) → \(b.name), \(route.count) \(route.count == 1 ? "move" : "moves")")
        for e in route { say("  \(e.label) → \(m.screen(named: e.to)?.name ?? e.to)") }
        return
      }
      warn(missing.isEmpty ? "no App Map knows both \"\(from)\" and \"\(to)\"" : "no known way in \(missing.joined(separator: ", "))")
      throw ExitCode(1)
    }
  }
}

struct ProposalsCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "proposals", abstract: "Review the changes runs suggest.",
                                                  subcommands: [List.self, Accept.self, Reject.self], defaultSubcommand: List.self)
  struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List proposals, newest first.")
    @OptionGroup var project: ProjectOptions
    @Option(help: "pending, accepted or rejected (default: all).") var state: ReviewState?
    @Flag(help: "Machine-readable output.") var json = false

    func run() async throws {
      let found = ProposalStore(root: project.workDir).list(state: state)
      if json { return try printJSON(found) }
      if found.isEmpty { say("no proposals"); return }
      for p in found {
        say("\(p.id)  [\(p.state.rawValue)\(p.approvalProgress.map { ", " + $0 } ?? "")] \(p.kind.rawValue): \(p.summary)")
        say("    \(p.playbookId) · \(p.scenario) · \(p.stepText)")
        if let b = p.before { say("    before: \(b)") }
        if let a = p.after { say("    after:  \(a)") }
        if let e = p.playbookEdit { say("    edit:   \(e)") }
      }
    }
  }
  struct Accept: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Apply a proposed change.")
    @Argument var id: String
    @OptionGroup var project: ProjectOptions
    func run() async throws {
      let p = try ProposalStore(root: project.workDir).accept(id: id)
      say(p.state == .accepted ? "accepted: \(p.summary)" : "approval recorded, still pending: \(p.approvalProgress ?? "")")
    }
  }
  struct Reject: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Discard a proposed change.")
    @Argument var id: String
    @OptionGroup var project: ProjectOptions
    func run() async throws { say("rejected: \(try ProposalStore(root: project.workDir).reject(id: id).summary)") }
  }
}
