// For whoever changes the app, person or agent: which tests does this change touch, and are the tests themselves worth trusting?
import ArgumentParser
import Engine
import Foundation
import UnderstudyCore

struct ProveCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "prove", abstract: "Test the test: it must pass twice without a model, and fail when its last action is left out. Names the checks that were true anyway.",
    discussion: "Exit code: 0 proven, 1 not proven, 2 could not be judged. Nothing is learned or recorded; the runs are in \(Brand.workDirName)/proofs/runs.")

  @Argument(help: "Playbook files.") var playbooks: [String]
  @OptionGroup var project: ProjectOptions
  @Option(help: "Device id or name (default: the first booted device of the playbook's platform).") var device: String?
  @Option(help: "Platform: ios or android.") var platform: Platform?
  @Option(help: "How many times it has to pass.") var times = 2
  @Option(help: "Only scenarios whose name contains this text.") var scenario: String?
  @Option(help: ArgumentHelp("Override test data (repeatable).", valueName: "name=value")) var data: [String] = []
  @Flag(help: "Print one JSON object per playbook.") var json = false

  func validate() throws { if !(1...20).contains(times) { throw ValidationError("--times must be from 1 to 20") } }

  func run() async throws {
    let overrides = try Dictionary(data.map(pair), uniquingKeysWith: { $1 })
    let files = playbooks.map { absolute($0).path }
    for f in files { _ = try RunSession.loadPlaybook(f, strict: true) }
    let work = project.root.appendingPathComponent(Brand.workDirName)
    let stop = StopSwitch()
    defer { stop.end() }
    var code: Int32 = 0
    for f in files {
      var request = RunRequest(playbookPath: f, deviceId: device, platform: platform, policy: .offline, outputRoot: "", memoryRoot: project.memory.path, scenarioFilter: scenario, data: overrides)
      request.strict = true
      if !json { say("\n\(URL(fileURLWithPath: f).lastPathComponent)") }
      do {
        let p = try await Prover.prove(request, times: times, proofRoot: work.appendingPathComponent("proofs/runs")) { r, what in
          if !json { say("  \(what)…") }
          return try await stop.run { try await RunSession.execute(r) }
        }
        if scenario == nil, data.isEmpty { try? Prover.keep(p, workDir: work) }       // a part is not the whole
        if json { say(String(decoding: try EngineJSON.encoder().encode(ProofLine(proof: p)), as: UTF8.self)) } else { Self.lines(p).forEach { say($0) } }
        code = RunSession.worse(code, p.error != nil ? 2 : p.proven ? 0 : 1)
      } catch {
        if json { say(String(decoding: (try? JSONSerialization.data(withJSONObject: ["playbook": f, "proven": false, "error": "\(error)"], options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)) }
        warn("error: \(error)"); code = 2
      }
    }
    if code != 0 { throw ExitCode(code) }
  }

  /// The proof with its verdict spelled out: a reader of the JSON should not have to work it out.
  struct ProofLine: Encodable {
    let proof: Proof
    private struct Extra: Encodable { var proven: Bool, provenScenarios: [String] }
    func encode(to e: Encoder) throws {
      try proof.encode(to: e)
      try Extra(proven: proof.proven, provenScenarios: proof.scenarios.filter(\.proven).map(\.name)).encode(to: e)
    }
  }

  static func lines(_ p: Proof) -> [String] {
    var out: [String] = []
    for s in p.scenarios {
      out.append("  \(s.proven ? "✓ proven" : p.error == nil && s.canFail == .no ? "✗ proves nothing" : "✗ not proven")  \(s.name)")
      out.append("      passed \(s.passes) of \(s.runs) \(s.runs == 1 ? "time" : "times") without a model")
      out.append("      \(s.detail)")
      out += s.problems.map { "      look at: \($0)" }
      out += checks(s).map { "      \($0)" }
      if !s.learned.isEmpty { out.append("      free wording, replayed from what a model decided: " + s.learned.map { "\"\($0)\"" }.joined(separator: ", ")) }
    }
    if let e = p.error { out.append("  ! could not be judged: \(e)") }
    return out
  }

  /// The checks a reader should look at, with their lines. Those a step in front of them made true are only counted.
  static func checks(_ s: ScenarioProof) -> [String] {
    guard let all = s.checks, !all.isEmpty else { return [] }
    let made = all.filter { $0.finding == .made }.count
    var out = ["\(made) of \(all.count) \(all.count == 1 ? "check" : "checks") \(made == 1 ? "was" : "were") made true by the steps before"]
    for c in all where !s.problems.contains(where: { $0.hasPrefix("\"\(c.text)\":") }) {
      let name = "line \(c.line), \(c.text): "
      switch c.finding {
      case .made, .unknown: break
      case .already: out.append(name + "it was true already before \"\(c.since ?? "")\", so it doesn't show whether that worked")
      case .start: out.append(name + "it is about the starting point; nothing was done before it")
      case .absent: out.append(name + "no screen showed that text, so it only notices if it turns up; is it spelled as in the app?")
      }
    }
    let unknown = all.filter { $0.finding == .unknown }.map { "\($0.line)" }
    if !unknown.isEmpty { out.append("\(unknown.count == 1 ? "line" : "lines") \(unknown.joined(separator: ", ")): the screens can't tell whether that was true before") }
    return out
  }
}

struct AffectedCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "affected", abstract: "Which playbooks may a code change touch, and what has none?",
    discussion: "Compares the working folder with the main branch: the texts the change adds and removes, and each playbook's `covers:`. A list to start from, not a verdict. Uses git; no model, no device.")

  @OptionGroup var project: ProjectOptions
  @Option(help: "Branch or commit to compare with (default: where this branch left the main branch).") var base: String?
  @Flag(help: "Print JSON.") var json = false
  @Flag(help: "Print only the paths of the playbooks to run, one a line, for `run`. When the risk is unknown, these are the ones tagged @smoke, or all.") var paths = false

  func run() async throws {
    let i = try ImpactFinder.run(root: project.root, base: base)
    if json { return say(String(decoding: try EngineJSON.encoder(pretty: true).encode(i), as: UTF8.self)) }
    if paths {
      if let f = i.fallback { warn("warning: \(f.reason)") }
      return i.toRun.forEach { say(project.project == "." ? $0 : project.root.appendingPathComponent($0).path) }
    }
    say("\(i.changedFiles.count) changed \(i.changedFiles.count == 1 ? "file" : "files") since \(i.base)")
    if i.affected.isEmpty, i.fallback == nil { say("\nNo change to app code was recognised.") } else if !i.affected.isEmpty { say("\nRun these:") }
    for h in i.affected {
      say("  \(h.path)  (\(h.proof))")
      h.reasons.forEach { say("      \($0)") }
      h.atRisk.forEach { say("      likely to fail: \($0)") }
    }
    if let f = i.fallback {
      say("\n\(f.reason)"); f.playbooks.prefix(20).forEach { say("  \($0)") }
      if f.playbooks.count > 20 { say("  and \(f.playbooks.count - 20) more; `--paths` prints them all") }
    }
    if !i.checkChanges.isEmpty { say("\nWhat the playbooks expect has changed. Someone should agree with each of these:"); i.checkChanges.forEach { say("  \($0.kind == "removed" ? "-" : "+") \($0.check)   (\($0.playbook), \($0.scenario))") } }
    if !i.uncovered.isEmpty { say("\nChanged, and no playbook answers for it, so nothing is known about the risk:"); i.uncovered.forEach { say("  \($0)") } }
    if !i.newTexts.isEmpty { say("\nNew texts no playbook names: " + i.newTexts.prefix(20).map { "\"\($0)\"" }.joined(separator: ", ") + (i.newTexts.count > 20 ? " and \(i.newTexts.count - 20) more" : "")) }
    i.notes.forEach { say("\nnote: \($0)") }
  }
}
