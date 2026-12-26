// Cucumber suite -> draft playbook: the feature verbatim, plus what each step's code did.
import Foundation
import UnderstudyCore

/// What the importer found for one step of the source feature.
public struct StepCoverage: Codable, Hashable, Sendable {
  public var scenario: String          // "Background" for background steps
  public var keyword: String
  public var text: String
  public var line: Int                 // in the source feature
  public var matched: Bool
  public var definition: String?       // "tests/steps/login.ts:6"
  public var pattern: String?
  public var arguments: [String]
  public var calls: [String]
  public var selectors: [String]       // "LoginScreen.tapOnLoginContainerButton -> ~button-login-container"
  public var literals: [String]
  public init(scenario: String, keyword: String, text: String, line: Int, matched: Bool = false, definition: String? = nil,
              pattern: String? = nil, arguments: [String] = [], calls: [String] = [], selectors: [String] = [], literals: [String] = []) {
    self.scenario = scenario; self.keyword = keyword; self.text = text; self.line = line; self.matched = matched
    self.definition = definition; self.pattern = pattern; self.arguments = arguments; self.calls = calls
    self.selectors = selectors; self.literals = literals
  }
}

public struct ImportResult: Codable, Sendable {
  public var markdown: String
  public var coverage: [StepCoverage]
  public var warnings: [String]
  public init(markdown: String, coverage: [StepCoverage], warnings: [String]) {
    self.markdown = markdown; self.coverage = coverage; self.warnings = warnings
  }
}

public enum CucumberImporter {
  public static func importFeature(at url: URL, stepsDir: URL?, meta: PlaybookMeta) throws -> ImportResult {
    let text: String
    do { text = try String(contentsOf: url, encoding: .utf8) }
    catch { throw UnderstudyError("import", "cannot read \(url.lastPathComponent): \(error.localizedDescription)") }

    let fileName = url.lastPathComponent
    let isMarkdown = fileName.lowercased().hasSuffix(".md")
    let split = try FrontMatter.split(text, syntax: isMarkdown ? .markdown : .classic, fileName: fileName)
    let doc = try GherkinParser.document(lines: split.lines, syntax: isMarkdown ? .markdown : .classic,
                                         fileName: fileName, language: "en")
    guard let feature = doc.feature else { throw UnderstudyError("import", "\(fileName):1: no Feature found") }

    var meta = meta
    if meta.id.isEmpty { meta.id = PlaybookParser.defaultId(path: url.path) }
    if meta.title == nil { meta.title = feature.name }
    if feature.language != "en" { meta.extra["language"] = feature.language }
    let root = projectRoot(of: url)
    if meta.source == nil { meta.source = relative(url, to: root) }

    var warnings: [String] = []
    var definitions: [StepDefinition] = []
    if let stepsDir {
      let scanned = try StepDefinitionScanner.scan(directory: stepsDir)
      definitions = scanned.definitions
      warnings += scanned.warnings
      if definitions.isEmpty { warnings.append("no step definitions found in \(stepsDir.lastPathComponent)") }
    }

    var coverage: [StepCoverage] = []
    var entries: [String] = []
    var pages: [URL: PageObject?] = [:]
    var described: [String: Int] = [:]    // definition+arguments -> step number that already shows its code

    func visit(_ scenario: String, _ steps: [GStep], sample: [String: String]) {
      for step in steps {
        var item = StepCoverage(scenario: scenario, keyword: step.keyword, text: step.text, line: step.line)
        guard stepsDir != nil else { coverage.append(item); continue }
        let concrete = sample.reduce(step.text) { $0.replacingOccurrences(of: "<\($1.key)>", with: $1.value) }
        let matches = definitions.compactMap { d in d.match(concrete).map { (d, $0) } }
        let number = coverage.count + 1
        let title = "### Step \(number) · \(step.keyword) \(step.text)"
        guard let (definition, arguments) = matches.first else {
          warnings.append("\(fileName):\(step.line): no step definition matches \"\(step.text)\"")
          coverage.append(item)
          entries.append("\(title)\n\nNo step definition found. Work out this step from the app.")
          continue
        }
        if matches.count > 1 {
          warnings.append("\(fileName):\(step.line): \(matches.count) step definitions match \"\(step.text)\"; used the first")
        }
        let location = "\(relative(definition.file, to: root)):\(definition.line)"
        var selectors: [String] = []
        for call in definition.calls {
          let parts = call.split(separator: ".").map(String.init)
          guard parts.count == 2, let file = definition.imports[parts[0]] else { continue }
          if pages[file] == nil { pages[file] = .some((try? String(contentsOf: file, encoding: .utf8)).map(PageObject.init(text:))) }
          let found = pages[file]??.selectors(method: parts[1]) ?? []
          if !found.isEmpty { selectors.append("\(call) -> \(found.joined(separator: ", "))") }
        }
        let body = redact(definition.body)
        if body.redacted { warnings.append("\(location): a literal credential was masked; put it in front-matter `data` as a secret: ref") }
        let literals = definition.literals.filter { !body.secrets.contains($0) }

        item.matched = true
        item.definition = location
        item.pattern = definition.pattern
        item.arguments = arguments
        item.calls = definition.calls
        item.selectors = selectors
        item.literals = literals
        coverage.append(item)

        var lines = [title, "", "- Definition: \(location), pattern \(definition.pattern)"]
        if !arguments.isEmpty { lines.append("- Arguments for this step: \(arguments.joined(separator: ", "))") }
        let key = "\(location) \(arguments.joined(separator: "\u{1}"))"
        if let earlier = described[key] {
          lines.append("- Same code as step \(earlier).")
        } else {
          described[key] = number
          if !selectors.isEmpty {
            lines.append("- Selectors used (`~x` is accessibility id `x`):")
            lines += selectors.map { "  - \($0)" }
          }
          if !literals.isEmpty { lines.append("- Literals: \(literals.map { "\"\($0)\"" }.joined(separator: ", "))") }
          lines += ["", "> ```ts"]
          lines += body.text.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> \($0)" }
          lines.append("> ```")
        }
        entries.append(lines.joined(separator: "\n"))
      }
    }

    func sample(_ s: GScenario) -> [String: String] {
      guard let ex = s.examples.first(where: { $0.rows.count > 1 }) else { return [:] }
      return Dictionary(zip(ex.rows[0], ex.rows[1]).map { ($0, $1) }, uniquingKeysWith: { a, _ in a })
    }
    if let bg = feature.background { visit("Background", bg.steps, sample: [:]) }
    for s in feature.scenarios { visit(s.name, s.steps, sample: sample(s)) }
    for r in feature.rules {
      if let bg = r.background { visit("Background", bg.steps, sample: [:]) }
      for s in r.scenarios { visit(s.name, s.steps, sample: sample(s)) }
    }

    var markdown = FrontMatter.render(meta) + GherkinWriter(syntax: .markdown, language: feature.language).write(doc)
    var notes: [String] = []
    if let existing = meta.notes ?? split.notes, !existing.isEmpty { notes.append(existing) }
    if !entries.isEmpty {
      notes.append("""
        Draft imported from \(relative(url, to: root)). The steps above are copied verbatim. Rewrite each abstract \
        step into concrete user-intent steps (see the importer skill's step phrasebook). What the original test \
        did, per step:
        """)
      // A backticked `@…` anywhere would read as a tag line to Gherkin tools.
      notes += entries.map { $0.replacingOccurrences(of: "`@", with: "` @") }
    }
    if !notes.isEmpty { markdown += "\n## Notes for the agent\n\n" + notes.joined(separator: "\n\n") + "\n" }
    return ImportResult(markdown: markdown, coverage: coverage, warnings: StepDefinitionScanner.unique(warnings))
  }

  // MARK: helpers

  /// Masks string values assigned to credential-like names, so secrets do not travel into playbooks.
  static func redact(_ body: String) -> (text: String, redacted: Bool, secrets: Set<String>) {
    let pattern = "(?i)((?:password|passwd|passcode|secret|token|api_?key)[\\w]*['\"]?\\s*[:=]\\s*)(['\"`])((?:\\\\.|(?!\\2).)*)\\2"
    guard let re = try? NSRegularExpression(pattern: pattern) else { return (body, false, []) }
    let ns = body as NSString
    let matches = re.matches(in: body, range: NSRange(location: 0, length: ns.length))
    var text = body
    var secrets = Set<String>()
    for m in matches.reversed() {
      let value = m.range(at: 3)
      guard value.length > 0, let r = Range(value, in: text) else { continue }
      secrets.insert(ns.substring(with: value))
      text.replaceSubrange(r, with: "••••")
    }
    return (text, !secrets.isEmpty, secrets)
  }

  /// The nearest ancestor holding package.json or .git, else the parent of the file's directory.
  static func projectRoot(of file: URL) -> URL {
    var dir = file.standardizedFileURL.deletingLastPathComponent()
    while dir.path != "/" {
      for marker in ["package.json", ".git"] where FileManager.default.fileExists(atPath: dir.appendingPathComponent(marker).path) {
        return dir
      }
      dir.deleteLastPathComponent()
    }
    return file.standardizedFileURL.deletingLastPathComponent().deletingLastPathComponent()
  }

  /// Never returns an absolute path: playbooks are committed and must not carry home directories.
  static func relative(_ url: URL, to root: URL) -> String {
    let path = url.standardizedFileURL.resolvingSymlinksInPath().path
    let base = root.standardizedFileURL.resolvingSymlinksInPath().path
    if path.hasPrefix(base + "/") { return String(path.dropFirst(base.count + 1)) }
    return url.pathComponents.suffix(2).joined(separator: "/")
  }
}
