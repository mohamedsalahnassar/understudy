// `.feature` ⇄ `.feature.md`. Keeps steps, tags, descriptions, rules, tables, doc strings and comments.
import Foundation
import UnderstudyCore

public enum PlaybookConverter {
  /// Classic Gherkin to a playbook. Never throws: if the input does not parse, the result carries the
  /// error and the original text as a quoted block, so it fails `validate` instead of losing anything.
  public static func featureToMarkdown(_ featureText: String, meta: PlaybookMeta) -> String {
    do {
      return try markdown(fromFeature: featureText, meta: meta)
    } catch {
      var meta = meta
      if meta.id.isEmpty { meta.id = "unconverted" }
      let quoted = TextUtil.lines(featureText).map { "> \($0)" }.joined(separator: "\n")
      return FrontMatter.render(meta) + "<!-- conversion failed: \(comment("\(error)")) -->\n\n" + quoted + "\n"
    }
  }

  /// Throwing form of `featureToMarkdown`.
  public static func markdown(fromFeature featureText: String, meta: PlaybookMeta, fileName: String = "input.feature") throws -> String {
    let split = try FrontMatter.split(featureText, syntax: .classic, fileName: fileName)
    let doc = try GherkinParser.document(lines: split.lines, syntax: .classic, fileName: fileName, language: "en")
    guard let feature = doc.feature else { throw UnderstudyError("parse", "\(fileName):1: no Feature found") }
    var meta = meta
    if meta.id.isEmpty { meta.id = PlaybookParser.slug(feature.name) }
    if feature.language != "en" { meta.extra["language"] = feature.language }
    var out = FrontMatter.render(meta) + GherkinWriter(syntax: .markdown, language: feature.language).write(doc)
    if let notes = meta.notes, !notes.isEmpty { out += "\n## Notes for the agent\n\n\(notes)\n" }
    return out
  }

  /// Playbook to classic Gherkin. Front-matter and the notes section have no Gherkin equivalent and are dropped.
  public static func markdownToFeature(_ mdText: String) throws -> String {
    let split = try FrontMatter.split(mdText, syntax: .markdown, fileName: "input.feature.md")
    let (meta, _) = try FrontMatter.meta(yaml: split.frontMatter, fileName: "input.feature.md")
    let doc = try GherkinParser.document(lines: split.lines, syntax: .markdown, fileName: "input.feature.md",
                                         language: meta.extra["language"] ?? "en")
    guard let feature = doc.feature else { throw UnderstudyError("parse", "input.feature.md:1: no Feature found") }
    return GherkinWriter(syntax: .classic, language: feature.language).write(doc)
  }

  static func comment(_ s: String) -> String {
    s.replacingOccurrences(of: "--", with: "- -").replacingOccurrences(of: "\n", with: " ")
  }
}

struct GherkinWriter {
  let syntax: GherkinSyntax
  let language: String
  private var out: [String] = []

  init(syntax: GherkinSyntax, language: String) {
    self.syntax = syntax
    self.language = language
  }

  private var dialect: GherkinDialect { GherkinDialect.all[language] ?? GherkinDialect.all["en"]! }
  private var md: Bool { syntax == .markdown }

  func write(_ doc: GDocument) -> String {
    var w = self
    guard let f = doc.feature else { return "" }
    if !md && language != "en" { w.out.append("# language: \(language)") }
    w.lead(f.comments, f.tags, indent: 0)
    w.header(level: 1, indent: 0, f.keyword, f.name)
    w.description(f.description, indent: 2)
    if let bg = f.background { w.background(bg, depth: 0) }
    for s in f.scenarios { w.scenario(s, depth: 0) }
    for r in f.rules {
      w.blank()
      w.lead(r.comments, r.tags, indent: 2)
      w.header(level: 2, indent: 2, r.keyword, r.name)
      w.description(r.description, indent: 4)
      if let bg = r.background { w.background(bg, depth: 1) }
      for s in r.scenarios { w.scenario(s, depth: 1) }
    }
    w.comments(doc.trailingComments, indent: 0)
    while w.out.last == "" { w.out.removeLast() }
    return w.out.joined(separator: "\n") + "\n"
  }

  // MARK: blocks

  private mutating func background(_ bg: GBackground, depth: Int) {
    let indent = 2 + depth * 2
    blank()
    comments(bg.comments, indent: indent)
    header(level: 2 + depth, indent: indent, bg.keyword, bg.name)
    description(bg.description, indent: indent + 2)
    steps(bg.steps, indent: indent + 2)
  }

  private mutating func scenario(_ s: GScenario, depth: Int) {
    let indent = 2 + depth * 2
    blank()
    lead(s.comments, s.tags, indent: indent)
    header(level: 2 + depth, indent: indent, s.keyword, s.name)
    description(s.description, indent: indent + 2)
    steps(s.steps, indent: indent + 2)
    for e in s.examples {
      blank()
      lead(e.comments, e.tags, indent: indent + 2)
      header(level: 3 + depth, indent: indent + 2, e.keyword, e.name)
      description(e.description, indent: indent + 4)
      if md { blank() }
      table(e.rows, indent: md ? 2 : indent + 4)
    }
  }

  private mutating func steps(_ steps: [GStep], indent: Int) {
    if md && !steps.isEmpty { blank() }
    for (i, s) in steps.enumerated() {
      comments(s.comments, indent: indent)
      let keywords = dialect.given + dialect.when + dialect.then + dialect.and + dialect.but
      var keyword = keywords.first { TextUtil.trim($0) == s.keyword } ?? s.keyword + " "
      if md && s.keyword == "*" {  // `*` is the list bullet in Markdown, so it needs a real keyword
        keyword = (i == 0 ? dialect.given : dialect.and).first { $0 != "* " } ?? "Given "
      }
      out.append(md ? "* \(keyword)\(s.text)" : "\(pad(indent))\(keyword)\(s.text)")
      let inner = md ? 2 : indent + 2
      if let t = s.table { table(t, indent: inner) }
      if let d = s.docString { docString(d, indent: inner) }
    }
  }

  // MARK: pieces

  private func pad(_ n: Int) -> String { String(repeating: " ", count: n) }

  private mutating func blank() {
    if let l = out.last, l != "" { out.append("") }
  }

  private mutating func comments(_ list: [String], indent: Int) {
    for c in list {
      out.append(md ? "<!-- \(PlaybookConverter.comment(c)) -->" : "\(pad(indent))# \(c)")
    }
  }

  private mutating func lead(_ c: [String], _ tags: [GTag], indent: Int) {
    comments(c, indent: indent)
    guard !tags.isEmpty else { return }
    if md { out.append(tags.map { "`\($0.name)`" }.joined(separator: " ")) }
    else { out.append(pad(indent) + tags.map(\.name).joined(separator: " ")) }
  }

  private mutating func header(level: Int, indent: Int, _ keyword: String, _ name: String) {
    let title = name.isEmpty ? "\(keyword):" : "\(keyword): \(name)"
    out.append(md ? "\(String(repeating: "#", count: level)) \(title)" : pad(level == 1 ? 0 : indent) + title)
  }

  private mutating func description(_ lines: [String], indent: Int) {
    guard !lines.isEmpty else { return }
    let common = lines.filter { !TextUtil.trim($0).isEmpty }.map { TextUtil.indent(of: $0) }.min() ?? 0
    if md { blank() }
    for line in lines {
      if TextUtil.trim(line).isEmpty { out.append(""); continue }
      var text = String(line.dropFirst(common))
      if isStructural(TextUtil.trim(text)) { text = "> " + text }
      out.append(md ? text : pad(indent) + text)
    }
  }

  /// A prose line that the target syntax would read as something else.
  private func isStructural(_ t: String) -> Bool {
    let classic = ClassicMatcher(dialect: dialect)
    if md {
      let m = MarkdownMatcher(dialect: dialect)
      return m.title(t) != nil || m.step(t) != nil || MarkdownMatcher.tags(t) != nil
        || MarkdownMatcher.fence(t) != nil || t.hasPrefix("|") || t.hasPrefix("#") || t.hasPrefix("<!--")
    }
    return t.hasPrefix("@") || classic.title(t) != nil || classic.step(t) != nil
  }

  private mutating func table(_ rows: [[String]], indent: Int) {
    guard !rows.isEmpty else { return }
    let cells = rows.map { $0.map {
      $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: "\\n")
    } }
    var width = [Int](repeating: md ? 3 : 0, count: cells.map(\.count).max() ?? 0)
    for row in cells { for (i, c) in row.enumerated() { width[i] = max(width[i], c.count) } }
    func line(_ row: [String]) -> String {
      let body = row.enumerated().map { " " + $1 + pad(width[$0] - $1.count) + " |" }.joined()
      return pad(indent) + "|" + body
    }
    for (n, row) in cells.enumerated() {
      out.append(line(row))
      if md && n == 0 { out.append(line(width.map { String(repeating: "-", count: $0) })) }
    }
  }

  private mutating func docString(_ d: GDocString, indent: Int) {
    var content = d.content.components(separatedBy: "\n")
    let fence: String
    if md {
      let longest = content.map { TextUtil.leftTrim($0).prefix(while: { $0 == "`" }).count }.max() ?? 0
      fence = String(repeating: "`", count: max(3, longest + 1))
    } else {
      func opens(_ f: String) -> Bool { content.contains { TextUtil.leftTrim($0).hasPrefix(f) } }
      if !opens("\"\"\"") { fence = "\"\"\"" }
      else if !opens("```") { fence = "```" }
      else {
        fence = "\"\"\""
        content = content.map { $0.replacingOccurrences(of: "\"\"\"", with: "\\\"\\\"\\\"") }
      }
    }
    out.append(pad(indent) + fence + d.mediaType)
    out += content.map { $0.isEmpty ? "" : pad(indent) + $0 }
    out.append(pad(indent) + fence)
  }
}
