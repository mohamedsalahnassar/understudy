// Public parsing API: text -> `Playbook` (Background prepended, Scenario Outlines expanded).
import Foundation
import UnderstudyCore

public enum PlaybookParser {
  public static func parse(fileAt url: URL) throws -> Playbook {
    let text: String
    do {
      text = try String(contentsOf: url, encoding: .utf8)
    } catch {
      throw UnderstudyError("parse", "\(url.lastPathComponent): cannot read file: \(error.localizedDescription)")
    }
    return try parse(text: text, path: url.path)
  }

  /// `path` selects the syntax (`.feature.md` or `.feature`), names the file in errors and seeds a default id.
  public static func parse(text: String, path: String) throws -> Playbook {
    let fileName = (path as NSString).lastPathComponent
    let syntax = self.syntax(of: text, path: path)
    let split = try FrontMatter.split(text, syntax: syntax, fileName: fileName)
    var (meta, keys) = try FrontMatter.meta(yaml: split.frontMatter, fileName: fileName)
    if let notes = split.notes { meta.notes = notes }

    let doc = try GherkinParser.document(lines: split.lines, syntax: syntax, fileName: fileName,
                                         language: meta.extra["language"] ?? "en")
    guard let feature = doc.feature else { throw UnderstudyError("parse", "\(fileName):1: no Feature found") }

    if !keys.contains("id") {
      let stem = defaultId(path: path)
      if syntax == .classic {
        meta.id = stem
        if meta.title == nil { meta.title = feature.name }
      } else {
        meta.id = stem
        meta.extra["idSource"] = "filename"
      }
    }

    let todos = ImportTodos.count(in: text)
    if todos > 0 { meta.extra[ImportTodos.key] = "\(todos)" }

    let description = feature.description.joined(separator: "\n")
    return Playbook(path: path, meta: meta, featureName: feature.name,
                    featureDescription: description.isEmpty ? nil : description,
                    scenarios: compile(feature))
  }

  static func syntax(of text: String, path: String) -> GherkinSyntax {
    let p = path.lowercased()
    if p.hasSuffix(".md") || p.hasSuffix(".markdown") { return .markdown }
    if p.hasSuffix(".feature") { return .classic }
    let looksMarkdown = text.range(of: "(?m)^#{1,6}[ \\t]+(Feature|Background|Rule|Scenario)\\b[^\\n]*:", options: .regularExpression) != nil
    return looksMarkdown ? .markdown : .classic
  }

  static func defaultId(path: String) -> String {
    var name = (path as NSString).lastPathComponent
    for suffix in [".md", ".markdown", ".feature"] where name.lowercased().hasSuffix(suffix) {
      name = String(name.dropLast(suffix.count))
    }
    return slug(name)
  }

  static func slug(_ s: String) -> String {
    let mapped = s.lowercased().map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." ? String($0) : "-" }.joined()
    let collapsed = mapped.split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
    return collapsed.isEmpty ? "playbook" : collapsed
  }

  // MARK: compile (mirrors Cucumber's pickle compiler)

  static func compile(_ feature: GFeature) -> [PlaybookScenario] {
    var out: [PlaybookScenario] = []
    let featureBackground = feature.background?.steps ?? []
    let featureTags = feature.tags.map(\.name)
    for s in feature.scenarios { expand(s, background: featureBackground, tags: featureTags, into: &out) }
    for rule in feature.rules {
      let background = featureBackground + (rule.background?.steps ?? [])
      let tags = featureTags + rule.tags.map(\.name)
      for s in rule.scenarios { expand(s, background: background, tags: tags, into: &out) }
    }
    return out
  }

  private static func expand(_ s: GScenario, background: [GStep], tags: [String], into out: inout [PlaybookScenario]) {
    let tags = tags + s.tags.map(\.name)
    if s.examples.isEmpty {
      let steps = s.steps.isEmpty ? [] : background + s.steps
      out.append(PlaybookScenario(name: s.name, tags: tags, line: s.line, steps: resolve(steps)))
      return
    }
    var row = 0
    for examples in s.examples {
      guard let header = examples.rows.first else { continue }
      for (index, values) in examples.rows.enumerated().dropFirst() {
        row += 1
        func fill(_ text: String) -> String {
          zip(header, values).reduce(text) { $0.replacingOccurrences(of: "<\($1.0)>", with: $1.1) }
        }
        let own = s.steps.map { step -> GStep in
          var step = step
          step.text = fill(step.text)
          step.table = step.table?.map { $0.map(fill) }
          if var doc = step.docString {
            doc.content = fill(doc.content)
            doc.mediaType = fill(doc.mediaType)
            step.docString = doc
          }
          return step
        }
        let steps = s.steps.isEmpty ? [] : background + own
        var scenario = PlaybookScenario(name: "\(fill(s.name)) [row \(row)]", tags: tags + examples.tags.map(\.name),
                                        line: examples.rowLines[index], steps: resolve(steps))
        scenario.examples = Dictionary(zip(header, values).map { ($0, $1) }, uniquingKeysWith: { a, _ in a })
        out.append(scenario)
      }
    }
  }

  private static func resolve(_ steps: [GStep]) -> [PlaybookStep] {
    var previous = StepKeyword.given
    return steps.map { s in
      if [.given, .when, .then].contains(s.category) { previous = s.category }
      return PlaybookStep(keyword: s.category, effectiveKeyword: previous, text: s.text, line: s.line,
                          docString: s.docString?.content, dataTable: s.table)
    }
  }
}
