// What every suite importer (WebdriverIO, Maestro, XCUITest) produces: draft playbooks, and one record per source
// step saying what became of it. Nothing is dropped silently: a step either has playbook steps, a TODO, or a reason.
import Foundation
import UnderstudyCore

public enum ImportStatus: String, Codable, Sendable, CaseIterable {
  case converted      // phrasebook steps with the same meaning
  case partial        // steps were written, but something the source did is missing: there is a TODO too
  case unsupported    // no step, only a TODO
  case runtime        // nothing to write: the runtime does it itself (waits, keyboard), or it is test data
}

public struct ImportedStep: Codable, Hashable, Sendable {
  public var scenario: String         // "Background" for set-up
  public var location: String         // "specs/login.spec.ts:18"
  public var source: String           // one line, secrets masked
  public var status: ImportStatus
  public var steps: [String]          // "When I tap \"OK\""
  public var reasons: [String]
}

public struct ImportedPlaybook: Codable, Sendable {
  public var name: String             // output path without the extension, relative to the output folder
  public var source: String
  public var markdown: String
  public var steps: [ImportedStep]
  /// What `PlaybookValidator` says about the draft; empty when it is valid.
  public var problems: [String]
}

public struct SuiteImport: Codable, Sendable {
  public var format: String
  public var playbooks: [ImportedPlaybook] = []
  public var parsedFiles = 0
  public var helperFiles: [String] = []    // read for the steps they provide, but no tests of their own
  public var failedFiles: [String] = []    // "path: why"
  public var warnings: [String] = []

  public var steps: [ImportedStep] { playbooks.flatMap(\.steps) }
  public func count(_ s: ImportStatus) -> Int { steps.filter { $0.status == s }.count }
  public var scenarioCount: Int { playbooks.reduce(0) { $0 + Set($1.steps.map(\.scenario)).subtracting(["Background", "Teardown"]).count } }

  public var summary: String {
    let n = steps.count
    func share(_ s: ImportStatus) -> String { "\(count(s)) (\(n == 0 ? 0 : Int((Double(count(s)) / Double(n) * 100).rounded()))%)" }
    return """
      files parsed: \(parsedFiles)/\(parsedFiles + failedFiles.count), playbooks: \(playbooks.count), \
      valid drafts: \(playbooks.filter(\.problems.isEmpty).count)
      source steps: \(n), converted: \(share(.converted)), partial: \(share(.partial)), \
      left to the runtime: \(share(.runtime)), unsupported: \(share(.unsupported))
      """
  }

  /// IMPORT_REPORT.md: one row per source step.
  public func report() -> String {
    func cell(_ s: String) -> String {
      s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "<", with: "&lt;")
    }
    func code(_ s: String) -> String { s.isEmpty ? "" : "`\(cell(s).replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "`", with: "'"))`" }
    var out = ["# Import report (\(format))", "",
               "Written by the importer; the playbooks beside it are **drafts**. Finish every `TODO(import)` before trusting a pass.", "",
               "| Status | Source steps | Meaning |", "|---|---|---|",
               "| converted | \(count(.converted)) | phrasebook steps with the same meaning |",
               "| partial | \(count(.partial)) | steps were written, but part of the source step is missing; see its TODO |",
               "| runtime | \(count(.runtime)) | no step needed: waits, keyboard handling, test data |",
               "| unsupported | \(count(.unsupported)) | not converted; see its TODO |", "",
               "Files parsed: \(parsedFiles) of \(parsedFiles + failedFiles.count). Drafts: \(playbooks.count), of which \(playbooks.filter(\.problems.isEmpty).count) pass `validate`.",
               "`I should see \"X\"` accepts a text that contains X as whole words, also where the source compared the whole text."]
    var reasons: [String: Int] = [:]
    for s in steps where s.status == .partial || s.status == .unsupported {
      for r in Set(s.reasons.map { $0.components(separatedBy: ": ").first! }) { reasons[r, default: 0] += 1 }
    }
    if !reasons.isEmpty {
      out += ["", "## Why steps are partial or unsupported", "", "| Reason | Steps |", "|---|---|"]
      out += reasons.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.map { "| \(cell($0.key)) | \($0.value) |" }
    }
    if !failedFiles.isEmpty { out += ["", "## Files that could not be read", ""] + failedFiles.map { "- \($0)" } }
    if !warnings.isEmpty { out += ["", "## Warnings", ""] + warnings.map { "- \($0)" } }
    for p in playbooks {
      out += ["", "## \(p.name)", "", "Source: `\(p.source)`"]
      if !p.problems.isEmpty { out += ["", "`validate` says:", ""] + p.problems.map { "- \(cell($0))" } }
      out += ["", "| Scenario | Source step | Playbook steps | Status |", "|---|---|---|---|"]
      for s in p.steps {
        let written = s.steps.map(code).joined(separator: "<br>")
        let why = s.reasons.isEmpty ? "" : ": " + cell(s.reasons.joined(separator: "; "))
        out.append("| \(cell(s.scenario)) | \(code(s.source)) (\(cell(s.location))) | \(written) | **\(s.status.rawValue)**\(why) |")
      }
    }
    return out.joined(separator: "\n") + "\n"
  }
}

/// What a source step turned into, in order.
enum ImportPiece: Equatable {
  enum Kind { case context, action, outcome }
  case step(Kind, String)
  /// `check`: the source verified something here. A scenario that loses its only check must not look complete.
  case todo(String, check: Bool)
  case runtime(String)
}

/// Collects the pieces of one playbook and renders it.
final class DraftBuilder {
  struct Entry { var source: String; var location: String; var pieces: [ImportPiece] }
  struct Scenario { var name: String; var tags: [String] = []; var entries: [Entry] = [] }

  var meta: PlaybookMeta
  var featureName: String
  var background = Scenario(name: "Background")
  var scenarios: [Scenario] = []
  var teardown = Scenario(name: "Teardown")
  private var secrets: [(value: String, name: String)] = []
  private var values: [String: String] = [:]     // literal that cannot stand inside a step -> data name

  init(meta: PlaybookMeta, featureName: String) { self.meta = meta; self.featureName = featureName }

  // MARK: literals

  static func namesASecret(_ s: String) -> Bool {
    s.range(of: "passw|passcode|passphrase|secret|token|api_?key|credential|(^|[^a-z])(pwd|pin|otp|cvv)([^a-z]|$)",
            options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// Registers a credential; from here on its value is written as `${name}` in steps and masked in excerpts.
  func secret(_ value: String, hint: String) {
    guard !value.isEmpty, !secrets.contains(where: { $0.value == value }) else { return }
    let base = hint.range(of: "pin|passcode", options: [.regularExpression, .caseInsensitive]) != nil ? "passcode"
      : hint.range(of: "token|key", options: [.regularExpression, .caseInsensitive]) != nil ? "token" : "password"
    let name = unused(base)
    secrets.append((value, name))
    meta.data[name] = "secret:\(meta.id)-\(name)"
  }

  /// A value the source reads from its environment: the run has to supply it.
  func external(_ name: String) -> String {
    if meta.data[name] == nil { meta.data[name] = "secret:\(name)" }
    return "${\(name)}"
  }

  private func unused(_ base: String) -> String {
    var name = base, n = 2
    while meta.data[name] != nil { name = "\(base)\(n)"; n += 1 }
    return name
  }

  /// The literal in step quotes, or nil when a step cannot carry it.
  func quoted(_ s: String) -> String? {
    if let known = secrets.first(where: { $0.value == s }) { return "\"${\(known.name)}\"" }
    if s.contains("\"") || s.contains("\n") { return nil }
    if s.range(of: "^\\$\\{[A-Za-z_]\\w*\\}$", options: .regularExpression) != nil, meta.data[String(s.dropFirst(2).dropLast())] != nil { return "\"\(s)\"" }
    if s.contains("<") || s.contains("${") {        // would read as a placeholder
      let name = values[s] ?? unused("value")
      values[s] = name
      meta.data[name] = s
      return "\"${\(name)}\""
    }
    return "\"\(s)\""
  }

  func masked(_ s: String) -> String {
    var out = CucumberImporter.redact(s).text
    for x in secrets.sorted(by: { $0.value.count > $1.value.count }) where x.value.count > 2 {
      out = out.replacingOccurrences(of: x.value, with: "••••")
    }
    return out
  }

  // MARK: output

  private func excerpt(_ s: String) -> String {
    let line = masked(s).components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.hasPrefix("//") && !$0.hasPrefix("#") }.joined(separator: " ")
    return line.count > 160 ? String(line.prefix(157)) + "..." : line
  }

  static func status(_ pieces: [ImportPiece]) -> ImportStatus {
    let steps = pieces.contains { if case .step = $0 { return true } else { return false } }
    let todos = pieces.contains { if case .todo = $0 { return true } else { return false } }
    return steps ? (todos ? .partial : .converted) : (todos ? .unsupported : .runtime)
  }

  func finish(name: String, source: String) -> ImportedPlaybook {
    var records: [ImportedStep] = []
    var body: [String] = ["# Feature: \(oneLine(featureName))"]

    func visit(_ s: Scenario, render: Bool) {
      var last: ImportPiece.Kind?
      for e in s.entries {
        let text = excerpt(e.source)
        var written: [String] = [], notes: [String] = []
        var lines: [String] = []
        for p in e.pieces {
          switch p {
          case let .step(kind, step):
            let word = kind == last ? "And" : kind == .context ? "Given" : kind == .action ? "When" : "Then"
            last = kind
            written.append("\(word) \(step)")
            lines.append("* \(word) \(step)")
          case let .todo(why, _):
            let why = masked(oneLine(why))
            guard !notes.contains(why) else { continue }
            notes.append(why)
            lines.append("<!-- # TODO(import): \(PlaybookConverter.comment(why)) -->")
          case let .runtime(why): if !notes.contains(why) { notes.append(why) }
          }
        }
        let status = Self.status(e.pieces)
        if status == .partial || status == .unsupported {        // why, not what was fine
          notes.removeAll { n in !e.pieces.contains { if case let .todo(w, _) = $0 { return masked(oneLine(w)) == n } else { return false } } }
        }
        records.append(ImportedStep(scenario: s.name, location: e.location, source: text, status: status, steps: written, reasons: notes))
        if render, !lines.isEmpty { body += ["", "<!-- Original: \(PlaybookConverter.comment(text)) -->"] + lines }
      }
    }
    if !background.entries.isEmpty {
      if background.entries.contains(where: { [.converted, .partial].contains(Self.status($0.pieces)) }) { body += ["", "## Background:"] }
      visit(background, render: true)
    }
    let setUp = background.entries.flatMap(\.pieces)
    var used = Set<String>()
    for var s in scenarios {
      let base = oneLine(s.name)
      s.name = base
      var n = 2
      while !used.insert(s.name).inserted { s.name = "\(base) (\(n))"; n += 1 }
      let own = s.entries.flatMap(\.pieces), all = setUp + own
      func any(_ test: (ImportPiece) -> Bool) -> Bool { all.contains(where: test) }
      var tags = s.tags
      if any({ if case .todo = $0 { return true } else { return false } }) { tags.append(ImportTodos.tag) }
      // Only a source test that itself checks nothing is marked as such; one whose checks were lost must fail `validate`.
      if !any({ if case .step(.outcome, _) = $0 { return true } else if case .todo(_, true) = $0 { return true } else { return false } }) {
        tags.append(PlaybookValidator.actionOnlyTag)
      }
      body.append("")
      if !tags.isEmpty { body.append(tags.map { "`@\($0)`" }.joined(separator: " ")) }
      body.append("## Scenario: \(s.name)")
      visit(s, render: true)
    }
    visit(teardown, render: false)
    body += ["", "## Notes for the agent", "", "Draft imported from \(source). Every TODO comment above is something the original did and this draft does not. "
      + "Finish them with the importer skill; IMPORT_REPORT.md lists them all."]
    meta.source = meta.source ?? source
    let markdown = FrontMatter.render(meta) + body.joined(separator: "\n") + "\n"
    let problems: [String]
    do { problems = PlaybookValidator.validate(try PlaybookParser.parse(text: markdown, path: (name as NSString).lastPathComponent + Brand.playbookExtension)) }
    catch { problems = ["\(error)"] }
    return ImportedPlaybook(name: name, source: source, markdown: markdown, steps: records, problems: problems)
  }

  private func oneLine(_ s: String) -> String {
    s.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
  }
}

/// App ids and platform, as given on the command line.
public struct ImportTarget: Sendable {
  public var app: [String: String]
  public var platform: Platform          // whose branches of the source are followed
  public init(ios: String? = nil, android: String? = nil, platform: Platform? = nil) {
    app = [:]
    if let ios { app["ios"] = ios }
    if let android { app["android"] = android }
    self.platform = platform ?? (ios == nil && android != nil ? .android : .ios)
  }
  var platforms: [Platform] { [Platform.ios, .android].filter { app[$0.rawValue] != nil } }
}

enum ImportFiles {
  /// Source files under `url` (or `url` itself), sorted. Hidden folders named by the caller are still walked.
  static func list(_ url: URL, extensions: Set<String>) throws -> [URL] {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { throw UnderstudyError("import", "not found: \(url.path)") }
    guard isDirectory.boolValue else { return [url.standardizedFileURL] }
    var out: [URL] = []
    let walker = FileManager.default.enumerator(at: url.standardizedFileURL, includingPropertiesForKeys: nil)
    while let f = walker?.nextObject() as? URL {
      if ["node_modules", ".git", "Pods", "DerivedData", ".build"].contains(f.lastPathComponent) { walker?.skipDescendants(); continue }
      if extensions.contains(f.pathExtension.lowercased()) { out.append(f.standardizedFileURL) }
    }
    return out.sorted { $0.path < $1.path }
  }
  static func root(of url: URL) -> URL {
    var isDirectory: ObjCBool = false
    FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
    return (isDirectory.boolValue ? url : url.deletingLastPathComponent()).standardizedFileURL
  }
  /// Output name of a source file: its path under `root`, with `/` kept and everything else made safe.
  static func name(_ file: URL, under root: URL, droppingSuffixes: [String] = []) -> String {
    var rel = CucumberImporter.relative(file, to: root)
    rel = (rel as NSString).deletingPathExtension
    for s in droppingSuffixes where rel.hasSuffix(s) { rel = String(rel.dropLast(s.count)) }
    return rel.split(separator: "/").map { part in
      part.replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-."))
    }.filter { !$0.isEmpty }.joined(separator: "/")
  }
  static func id(_ name: String) -> String {
    let s = name.replacingOccurrences(of: "[^A-Za-z0-9._-]+", with: "-", options: .regularExpression)
    return s.first?.isLetter == true || s.first?.isNumber == true ? s : "x" + s
  }
}
