// `understudy discover init` and `discover rules`: the questionnaire and the compiled safety rules.
import ArgumentParser
import Engine
import Foundation
import UnderstudyCore

struct DiscoverInitCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "init", abstract: "Answer the 17 discovery questions and compile them (writes .suite/discovery.yaml).")
  @Option(help: ArgumentHelp("Answers file (YAML) to use instead of asking. It is checked, then copied to .suite/discovery.yaml.", valueName: "file")) var answers: String?
  @OptionGroup var project: ProjectOptions

  func run() async throws {
    let target = project.root.appendingPathComponent(DiscoveryFile.relativePath)
    var a: DiscoveryAnswers
    if let answers {
      a = try DiscoveryFile.parse(try read(answers), file: answers)
    } else {
      guard isatty(STDIN_FILENO) != 0 else {
        throw UnderstudyError("discovery", "no terminal to ask on: pass --answers <file.yaml>, or run this in a terminal")
      }
      a = (try? DiscoveryFile.load(target)) ?? DiscoveryAnswers()
      try Self.ask(&a)
    }
    try DiscoveryFile.save(a, to: target)
    let c = try DiscoveryFile.compile(a, project: project.root)
    say("wrote \(target.path)")
    say("compiled: \(c.rules.count) action rules (\(BuiltinGuardRules.rules.count) built in), \(c.deepLinkShortcuts.count) deep-link shortcuts, \(c.interruptHints.count) pop-up hints, model policy \(c.modelPolicy ?? "not set (default local)")")
    if c.toolsStubWritten { say("wrote a commented .suite/tools.yaml stub from question 6") }
    if !c.outOfScope.isEmpty { say("out of scope while exploring: \(c.outOfScope.joined(separator: ", "))") }
    say("see them with: \(Brand.cliName) discover rules --project \(project.project)")
  }

  /// One question at a time; an empty line skips it (and keeps an earlier answer).
  static func ask(_ a: inout DiscoveryAnswers) throws {
    say("Discovery questionnaire: 17 questions. Press return to skip one. Lists: one item per line, a blank line ends the list.")
    for q in DiscoveryFile.questions {
      say("\n\(q.number). \(q.prompt)")
      var text = ""
      switch q.kind {
      case .list, .accounts:
        say("   (\(q.hint))")
        var lines: [String] = []
        while true { fputs("   > ", stdout); fflush(stdout); guard let l = readLine(), !l.trimmingCharacters(in: .whitespaces).isEmpty else { break }; lines.append(l) }
        text = lines.joined(separator: "\n")
      case .choice(let options):
        fputs("   [\(options.joined(separator: "/"))] > ", stdout); fflush(stdout); text = readLine() ?? ""
      case .yesNo:
        fputs("   [y/N] > ", stdout); fflush(stdout); text = readLine() ?? ""
      case .text:
        fputs("   > ", stdout); fflush(stdout); text = readLine() ?? ""
      }
      do { try DiscoveryFile.set(q, from: text, in: &a) } catch { warn("   \((error as? UnderstudyError)?.message ?? "\(error)") (skipped)") }
    }
  }
}

struct DiscoverRulesCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "rules", abstract: "Print the action rules the guard enforces and where each came from.")
  @OptionGroup var project: ProjectOptions
  @Option(help: ArgumentHelp("Tool catalogue whose policy.deny_actions to include (default: the first .suite/tools.yaml at or above the project).", valueName: "path")) var tools: String?
  @Flag(help: "Print JSON.") var json = false

  func run() async throws {
    // Rules are found from a playbook's folder; the project folder stands in for it.
    let rules = try GuardRules.load(playbook: project.root, toolsPath: tools.map { absolute($0).path })
    if json {
      let data = try EngineJSON.encoder(pretty: true).encode(rules)
      say(String(decoding: data, as: UTF8.self)); return
    }
    say("\(rules.count) action rules (checked against a control's label, identifier and role before it is tapped or typed into):")
    for r in rules {
      let roles = r.roles.map { " [\($0.joined(separator: ","))]" } ?? ""
      say("  \(r.effect == .deny ? "deny   " : "confirm") \"\(r.pattern)\"\(roles)  from \(r.source ?? "?"): \(r.reason)")
    }
  }
}
