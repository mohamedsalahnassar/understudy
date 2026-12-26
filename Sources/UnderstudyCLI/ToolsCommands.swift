import ArgumentParser
import Engine
import Foundation
import ToolKit
import UnderstudyCore

/// `understudy tools list | search | call`: the tool catalogue from `.suite/tools.yaml`, usable by hand.
struct ToolsCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "tools", abstract: "List, search and call the tools in .suite/tools.yaml.",
    discussion: "Policy applies: mutating tools are refused unless the policy allows them or you pass --approve <tool>. Secrets are resolved only for the call and never printed.",
    subcommands: [List.self, Search.self, Call.self])

  struct Options: ParsableArguments {
    @Option(help: ArgumentHelp("Tool catalogue (default: the first .suite/tools.yaml at or above the current folder).", valueName: "path")) var tools: String?
    @Option(help: "Environment profile from the catalogue (default: the first one).") var env: String?
    @Option(help: ArgumentHelp("Folder to start looking for .suite/tools.yaml from.", valueName: "dir")) var from: String?
    @Option(name: .customLong("approve"), help: ArgumentHelp("Allow this tool even if it is mutating or needs confirmation. Repeatable.", valueName: "tool")) var approve: [String] = []
    @Option(help: ArgumentHelp("Append one JSON line per call to this file.", valueName: "path")) var audit: String?

    func catalog() throws -> SuiteToolCatalog {
      func url(_ p: String) -> URL { URL(fileURLWithPath: (p as NSString).expandingTildeInPath, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).standardizedFileURL }
      do {
        let c = try SuiteToolCatalog.discover(ToolCatalogOptions(toolsFile: tools.map(url), searchFrom: from.map(url), environment: env,
                                                                 approvals: approve, auditURL: audit.map(url)))
        // Org policy lock: egress attempts outside a run go to <suite root>/<work dir>/egress.jsonl.
        PolicyCLI.attachLog(workDir: c.configFile.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(Brand.workDirName))
        return c
      } catch let e as UnderstudyError { throw ValidationError(e.message) }
    }
  }

  static func line(_ t: ToolSpec) -> String {
    let flag = t.readOnly ? "read" : (t.destructive ? "DESTRUCTIVE" : "write")
    return "\(t.name)  [\(t.kind.rawValue), \(flag)]  \(t.description.split(separator: "\n").first.map(String.init) ?? "")"
  }

  struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "List every tool the policy lets you see.")
    @OptionGroup var o: Options
    @Flag(help: "Print JSON.") var json = false
    func run() async throws {
      let c = try o.catalog(); defer { Task { await c.shutdown() } }
      let tools = try await c.tools()
      if json { print(String(decoding: try JSONEncoder.pretty.encode(tools), as: UTF8.self)) } else { tools.forEach { print(ToolsCommand.line($0)) } }
      for (src, why) in await c.sourceErrors().sorted(by: { $0.key < $1.key }) { FileHandle.standardError.write(Data("warning: source \(src) unavailable: \(why)\n".utf8)) }
      await c.shutdown()
    }
  }

  struct Search: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Rank tools against a question (BM25 over name, description and parameters).")
    @OptionGroup var o: Options
    @Argument(help: "What you want to do, e.g. \"cancel an order\".") var query: String
    @Option(name: .customLong("prefer"), help: "Boost tools matching this glob, e.g. shop-api.*. Repeatable.") var prefer: [String] = []
    @Option(help: "How many to show.") var limit = 5
    func run() async throws {
      let c = try o.catalog()
      for t in try await c.search(query, prefer: prefer, limit: limit) { print(ToolsCommand.line(t)) }
      await c.shutdown()
    }
  }

  struct Call: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Call one tool. Prints the record as JSON; exits 1 if the call did not succeed.")
    @OptionGroup var o: Options
    @Argument(help: "Qualified name, e.g. shop-api.get_order.") var tool: String
    @Option(help: "Arguments as a JSON object. Values may be secret://… references.") var args = "{}"
    func run() async throws {
      let c = try o.catalog()
      // The action guard covers manual calls too: built-in deny rules, discovery `forbidden`, `deny_actions`, org `denyActions`.
      let rules = try GuardRules.load(playbook: c.configFile, toolsPath: c.configFile.path)
      let r = await GuardedToolCatalog(c, rules: rules, confirm: GuardConfirm.terminal).call(tool, argumentsJSON: args, purpose: .manual)
      await c.shutdown()
      print(String(decoding: try JSONEncoder.pretty.encode(r), as: UTF8.self))
      if !r.ok { throw ExitCode(r.error?.hasPrefix("environment:") == true ? 2 : 1) }
    }
  }
}

private extension JSONEncoder {
  static var pretty: JSONEncoder { let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; e.dateEncodingStrategy = .iso8601; return e }
}
