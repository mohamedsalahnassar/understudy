// Builds a GDocument from lines. Classic syntax is strict (unexpected content is an error);
// Markdown syntax treats anything it does not recognise as prose.
import Foundation
import UnderstudyCore

struct GherkinParser {
  private enum Section {
    case none, featureHeader, ruleHeader, background, scenario, examples
  }

  let syntax: GherkinSyntax
  let fileName: String
  private var language: String
  private var dialect: GherkinDialect

  private var document = GDocument()
  private var section: Section = .none
  private var tags: [GTag] = []
  private var comments: [String] = []
  private var descriptionOpen = false
  private var inRule = false

  // Docstring being read
  private var docFence: String?
  private var docIndent = 0
  private var docLines: [String] = []
  private var docMedia = ""
  private var docLine = 0
  private var docIsProse = false      // Markdown fenced block that belongs to no step

  private var tableOpen = false       // a table/docstring may still attach to the last step
  private var htmlComment: [String]?  // multi-line <!-- … --> being read (Markdown)

  init(syntax: GherkinSyntax, fileName: String, language: String = "en") throws {
    self.syntax = syntax
    self.fileName = fileName
    self.language = language
    guard let d = GherkinDialect.all[language] else {
      throw UnderstudyError("parse", "\(fileName):1: unknown language \"\(language)\"")
    }
    self.dialect = d
  }

  private func fail(_ line: Int, _ message: String) -> UnderstudyError {
    UnderstudyError("parse", "\(fileName):\(line): \(message)")
  }

  mutating func parse(lines: [String]) throws -> GDocument {
    for (i, raw) in lines.enumerated() {
      try consume(raw, i + 1)
    }
    if docFence != nil && !docIsProse { throw fail(docLine, "unterminated doc string") }
    if !tags.isEmpty && syntax == .classic { throw fail(tags[0].line, "tags are not followed by a Feature, Rule, Scenario or Examples") }
    if syntax == .markdown && document.feature == nil {
      document.feature = implicitFeature(lines)
    }
    document.trailingComments = comments
    return document
  }

  // MARK: line dispatch

  private mutating func consume(_ raw: String, _ n: Int) throws {
    let trimmed = TextUtil.leftTrim(raw)

    if let fence = docFence {
      try consumeDocString(raw: raw, trimmed: trimmed, fence: fence, n)
      return
    }
    if syntax == .markdown { try consumeMarkdown(raw, trimmed, n) } else { try consumeClassic(raw, trimmed, n) }
  }

  private mutating func consumeClassic(_ raw: String, _ trimmed: String, _ n: Int) throws {
    let matcher = ClassicMatcher(dialect: dialect)

    if trimmed.isEmpty {
      if descriptionOpen { appendDescription(raw) }
      return
    }
    if trimmed.hasPrefix("#") {
      if section == .none && tags.isEmpty,
         let m = trimmed.range(of: "^#\\s*language\\s*:\\s*[a-zA-Z\\-_]+\\s*$", options: .regularExpression) {
        let code = TextUtil.trim(String(trimmed[m].drop(while: { $0 != ":" }).dropFirst()))
        guard let d = GherkinDialect.all[code] else { throw fail(n, "unknown language \"\(code)\"") }
        language = code
        dialect = d
        return
      }
      comments.append(TextUtil.trim(String(trimmed.dropFirst())))
      return
    }
    if trimmed.hasPrefix("@") {
      guard let names = matcher.tags(trimmed) else { throw fail(n, "a tag may not contain whitespace") }
      tags += names.map { GTag(name: $0, line: n) }
      descriptionOpen = false
      tableOpen = false
      return
    }
    if let t = matcher.title(trimmed), accepts(t.kind) {
      try open(t.kind, keyword: t.keyword, name: t.name, n)
      return
    }
    if !tags.isEmpty { throw fail(n, "expected a Feature, Rule, Scenario or Examples line after tags, got \"\(TextUtil.trim(raw))\"") }
    if acceptsSteps, let s = matcher.step(trimmed) {
      addStep(s, n)
      return
    }
    if trimmed.hasPrefix("|") && (tableOpen || section == .examples) {
      try addRow(TextUtil.tableCells(trimmed), n)
      return
    }
    if tableOpen, lastStepHasNoDocString {
      for fence in ["\"\"\"", "```"] where trimmed.hasPrefix(fence) {
        openDocString(fence: fence, media: TextUtil.trim(String(trimmed.dropFirst(fence.count))), indent: TextUtil.indent(of: raw), n)
        return
      }
    }
    if descriptionOpen {
      appendDescription(raw)
      return
    }
    throw fail(n, "unexpected \"\(TextUtil.trim(raw))\"")
  }

  private mutating func consumeMarkdown(_ raw: String, _ trimmed: String, _ n: Int) throws {
    let matcher = MarkdownMatcher(dialect: dialect)

    if htmlComment != nil {
      if let end = trimmed.range(of: "-->") {
        htmlComment!.append(String(trimmed[..<end.lowerBound]))
        comments += htmlComment!.map(TextUtil.trim).filter { !$0.isEmpty }
        htmlComment = nil
      } else {
        htmlComment!.append(trimmed)
      }
      return
    }
    if trimmed.hasPrefix("<!--") {
      let body = trimmed.dropFirst(4)
      if let end = body.range(of: "-->") {
        comments.append(TextUtil.trim(String(body[..<end.lowerBound])))
      } else {
        htmlComment = [String(body)]
      }
      return
    }
    if trimmed.isEmpty {
      if descriptionOpen { appendDescription("") }
      return
    }
    if let names = MarkdownMatcher.tags(trimmed) {
      tags += names.map { GTag(name: $0, line: n) }
      descriptionOpen = false
      tableOpen = false
      return
    }
    if let t = matcher.title(trimmed), accepts(t.kind) {
      try open(t.kind, keyword: t.keyword, name: t.name, n)
      return
    }
    if MarkdownMatcher.headingLevel(trimmed) > 0 {
      // Any other heading is prose and ends the current step list's attachments.
      tableOpen = false
      return
    }
    if acceptsSteps, let s = matcher.step(trimmed) {
      addStep(s, n)
      return
    }
    if MarkdownMatcher.isTableRow(raw) && (tableOpen || section == .examples) {
      let cells = TextUtil.tableCells(trimmed)
      if !MarkdownMatcher.isSeparatorRow(cells) { try addRow(cells, n) }
      return
    }
    if let f = MarkdownMatcher.fence(trimmed) {
      docIsProse = !(tableOpen && lastStepHasNoDocString)
      openDocString(fence: f.fence, media: f.info, indent: TextUtil.indent(of: raw), n)
      return
    }
    if descriptionOpen { appendDescription(raw) }
  }

  // MARK: state helpers

  private var acceptsSteps: Bool {
    section == .background || section == .scenario
  }

  private func accepts(_ kind: TitleKind) -> Bool {
    switch kind {
    case .feature: return document.feature == nil
    case .rule: return document.feature != nil
    case .scenario: return document.feature != nil || syntax == .markdown
    case .background:
      guard tags.isEmpty else { return false }
      if document.feature == nil { return syntax == .markdown }
      if inRule { return section == .ruleHeader }
      return section == .featureHeader
    case .examples: return section == .scenario || section == .examples
    }
  }

  private mutating func take() -> (comments: [String], tags: [GTag]) {
    defer { comments = []; tags = [] }
    return (comments, tags)
  }

  private mutating func ensureFeature() {
    if document.feature == nil {
      // Markdown without a "# Feature:" heading; the name is filled in after parsing.
      document.feature = GFeature(language: language, keyword: dialect.feature.first ?? "Feature", name: "", line: 0)
    }
  }

  private mutating func open(_ kind: TitleKind, keyword: String, name: String, _ n: Int) throws {
    let lead = take()
    tableOpen = false
    descriptionOpen = true
    switch kind {
    case .feature:
      document.feature = GFeature(language: language, comments: lead.comments, tags: lead.tags, keyword: keyword, name: name, line: n)
      section = .featureHeader
    case .rule:
      ensureFeature()
      document.feature!.rules.append(GRule(comments: lead.comments, tags: lead.tags, keyword: keyword, name: name, line: n))
      inRule = true
      section = .ruleHeader
    case .background:
      ensureFeature()
      let bg = GBackground(comments: lead.comments, keyword: keyword, name: name, line: n)
      if inRule { document.feature!.rules[document.feature!.rules.count - 1].background = bg } else { document.feature!.background = bg }
      section = .background
    case .scenario:
      ensureFeature()
      let sc = GScenario(comments: lead.comments, tags: lead.tags, keyword: keyword, name: name, line: n)
      if inRule { document.feature!.rules[document.feature!.rules.count - 1].scenarios.append(sc) } else { document.feature!.scenarios.append(sc) }
      section = .scenario
    case .examples:
      withScenario { $0.examples.append(GExamples(comments: lead.comments, tags: lead.tags, keyword: keyword, name: name, line: n)) }
      section = .examples
    }
  }

  private mutating func withScenario(_ body: (inout GScenario) -> Void) {
    if inRule {
      let r = document.feature!.rules.count - 1
      body(&document.feature!.rules[r].scenarios[document.feature!.rules[r].scenarios.count - 1])
    } else {
      body(&document.feature!.scenarios[document.feature!.scenarios.count - 1])
    }
  }

  private mutating func withSteps(_ body: (inout [GStep]) -> Void) {
    if section == .background {
      if inRule { body(&document.feature!.rules[document.feature!.rules.count - 1].background!.steps) }
      else { body(&document.feature!.background!.steps) }
    } else if section == .scenario {
      withScenario { body(&$0.steps) }
    }
  }

  private var lastStep: GStep? {
    guard let f = document.feature else { return nil }
    switch section {
    case .background: return inRule ? f.rules.last?.background?.steps.last : f.background?.steps.last
    case .scenario: return (inRule ? f.rules.last?.scenarios.last : f.scenarios.last)?.steps.last
    default: return nil
    }
  }

  private var lastStepHasNoDocString: Bool { lastStep != nil && lastStep?.docString == nil }

  private mutating func addStep(_ s: StepMatch, _ n: Int) {
    // Pending tags stay pending: in Markdown, list items may sit between a tag line and its keyword.
    let step = GStep(keyword: s.keyword, category: s.category, text: s.text, line: n, comments: comments)
    comments = []
    descriptionOpen = false
    tableOpen = true
    withSteps { $0.append(step) }
  }

  private mutating func addRow(_ cells: [String], _ n: Int) throws {
    descriptionOpen = false
    if section == .examples {
      var mismatch = false
      withScenario { sc in
        var ex = sc.examples[sc.examples.count - 1]
        if let header = ex.rows.first, header.count != cells.count { mismatch = true }
        ex.rows.append(cells)
        ex.rowLines.append(n)
        sc.examples[sc.examples.count - 1] = ex
      }
      if mismatch { throw fail(n, "inconsistent cell count within the table") }
    } else {
      if let first = lastStep?.table?.first, first.count != cells.count { throw fail(n, "inconsistent cell count within the table") }
      withSteps { steps in
        steps[steps.count - 1].table = (steps[steps.count - 1].table ?? []) + [cells]
      }
    }
  }

  private mutating func openDocString(fence: String, media: String, indent: Int, _ n: Int) {
    docFence = fence
    docMedia = media
    docIndent = indent
    docLine = n
    docLines = []
  }

  private mutating func consumeDocString(raw: String, trimmed: String, fence: String, _ n: Int) throws {
    let closes = syntax == .markdown ? TextUtil.trim(trimmed) == fence : trimmed.hasPrefix(fence)
    if closes {
      docFence = nil
      if docIsProse { docIsProse = false; return }
      let doc = GDocString(content: docLines.joined(separator: "\n"), mediaType: docMedia, line: docLine)
      withSteps { $0[$0.count - 1].docString = doc }
      return
    }
    var line: String
    if TextUtil.indent(of: raw) >= docIndent {
      line = String(Substring(raw.unicodeScalars.dropFirst(docIndent)))
    } else {
      line = trimmed
    }
    if fence == "\"\"\"" { line = line.replacingOccurrences(of: "\\\"\\\"\\\"", with: "\"\"\"") }
    if fence == "```" { line = line.replacingOccurrences(of: "\\`\\`\\`", with: "```") }
    docLines.append(line)
  }

  private mutating func appendDescription(_ raw: String) {
    var lines: (inout [String]) -> Void = { $0.append(raw) }
    if TextUtil.trim(raw).isEmpty { lines = { if !$0.isEmpty { $0.append(raw) } } }
    guard document.feature != nil else { return }
    switch section {
    case .none: break
    case .featureHeader: lines(&document.feature!.description)
    case .ruleHeader: lines(&document.feature!.rules[document.feature!.rules.count - 1].description)
    case .background:
      if inRule { lines(&document.feature!.rules[document.feature!.rules.count - 1].background!.description) }
      else { lines(&document.feature!.background!.description) }
    case .scenario: withScenario { lines(&$0.description) }
    case .examples: withScenario { lines(&$0.examples[$0.examples.count - 1].description) }
    }
  }

  /// Markdown documents may omit "# Feature:"; the first line of prose is the feature name.
  private func implicitFeature(_ lines: [String]) -> GFeature? {
    let name = Self.firstProseLine(lines)
    guard !name.isEmpty else { return nil }
    return GFeature(language: language, keyword: dialect.feature.first ?? "Feature", name: name, line: 1)
  }

  static func firstProseLine(_ lines: [String]) -> String {
    for raw in lines {
      let t = TextUtil.trim(raw)
      if t.isEmpty || t.hasPrefix("<!--") || MarkdownMatcher.tags(t) != nil { continue }
      return TextUtil.trim(String(t.drop(while: { $0 == "#" })))
    }
    return ""
  }

  /// Parses and fills in names that are only known after the whole document has been read.
  static func document(lines: [String], syntax: GherkinSyntax, fileName: String, language: String) throws -> GDocument {
    var parser = try GherkinParser(syntax: syntax, fileName: fileName, language: language)
    var doc = try parser.parse(lines: lines)
    if syntax == .markdown, doc.feature != nil, doc.feature!.line == 0 {
      doc.feature!.name = firstProseLine(lines)
      doc.feature!.line = 1
    }
    trimDescriptions(&doc)
    return doc
  }

  private static func trimDescriptions(_ doc: inout GDocument) {
    func trim(_ l: inout [String]) {
      while let f = l.first, TextUtil.trim(f).isEmpty { l.removeFirst() }
      while let f = l.last, TextUtil.trim(f).isEmpty { l.removeLast() }
    }
    func scenario(_ s: inout GScenario) {
      trim(&s.description)
      for i in s.examples.indices { trim(&s.examples[i].description) }
    }
    guard doc.feature != nil else { return }
    trim(&doc.feature!.description)
    if doc.feature!.background != nil { trim(&doc.feature!.background!.description) }
    for i in doc.feature!.scenarios.indices { scenario(&doc.feature!.scenarios[i]) }
    for r in doc.feature!.rules.indices {
      trim(&doc.feature!.rules[r].description)
      if doc.feature!.rules[r].background != nil { trim(&doc.feature!.rules[r].background!.description) }
      for i in doc.feature!.rules[r].scenarios.indices { scenario(&doc.feature!.rules[r].scenarios[i]) }
    }
  }
}
