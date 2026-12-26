// Line matchers for classic Gherkin and Markdown-with-Gherkin. These follow the official Cucumber
// token matchers (GherkinClassicTokenMatcher / GherkinInMarkdownTokenMatcher, MIT).
import Foundation
import UnderstudyCore

struct GherkinDialect: Decodable {
  var feature, rule, background, scenario, scenarioOutline, examples: [String]
  var given, when, then, and, but: [String]

  static let all: [String: GherkinDialect] = {
    (try? JSONDecoder().decode([String: GherkinDialect].self, from: Data(GherkinDialects.json.utf8))) ?? [:]
  }()

  /// Step keywords (each with its trailing space, as in the dialect table), longest first.
  var stepKeywords: [String] {
    var seen = Set<String>()
    return (given + when + then + and + but)
      .filter { seen.insert($0).inserted }
      .sorted { $0.count > $1.count }
  }

  func category(of keyword: String) -> StepKeyword {
    if keyword == "* " { return .star }
    if and.contains(keyword) { return .and }
    if but.contains(keyword) { return .but }
    if given.contains(keyword) { return .given }
    if when.contains(keyword) { return .when }
    if then.contains(keyword) { return .then }
    return .star
  }
}

enum TitleKind { case feature, rule, background, scenario, examples }

enum TextUtil {
  static func isSpace(_ c: Unicode.Scalar) -> Bool { c.properties.isWhitespace }

  static func trim(_ s: String) -> String {
    var scalars = Substring(s).unicodeScalars
    while let f = scalars.first, isSpace(f) { scalars.removeFirst() }
    while let l = scalars.last, isSpace(l) { scalars.removeLast() }
    return String(Substring(scalars))
  }

  static func leftTrim(_ s: String) -> String {
    var scalars = Substring(s).unicodeScalars
    while let f = scalars.first, isSpace(f) { scalars.removeFirst() }
    return String(Substring(scalars))
  }

  static func indent(of s: String) -> Int { s.unicodeScalars.prefix(while: isSpace).count }

  static func lines(_ text: String) -> [String] {
    var t = text.replacingOccurrences(of: "\r\n", with: "\n")
    if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
    return t.components(separatedBy: "\n")
  }

  /// Splits a table row, applying the `\|`, `\\`, `\n` escapes. Text before the first and after the last pipe is dropped.
  static func tableCells(_ line: String) -> [String] {
    let cellSpace: Set<Unicode.Scalar> = [" ", "\t", "\u{0B}", "\u{0C}", "\r", "\u{85}", "\u{A0}"]
    var cells: [String] = []
    var cell = String.UnicodeScalarView()
    var first = true
    var it = leftTrim(line).unicodeScalars.makeIterator()
    while let c = it.next() {
      if c == "|" {
        if first {
          first = false
        } else {
          var s = cell[...]
          while let f = s.first, cellSpace.contains(f) { s.removeFirst() }
          while let l = s.last, cellSpace.contains(l) { s.removeLast() }
          cells.append(String(String.UnicodeScalarView(s)))
        }
        cell = String.UnicodeScalarView()
      } else if c == "\\" {
        guard let n = it.next() else { cell.append("\\"); break }
        if n == "n" {
          cell.append("\n")
        } else {
          if n != "|" && n != "\\" { cell.append("\\") }
          cell.append(n)
        }
      } else {
        cell.append(c)
      }
    }
    return cells
  }
}

struct StepMatch { var keyword: String; var category: StepKeyword; var text: String }

struct ClassicMatcher {
  var dialect: GherkinDialect

  func title(_ trimmed: String) -> (kind: TitleKind, keyword: String, name: String)? {
    let groups: [(TitleKind, [String])] = [
      (.feature, dialect.feature), (.rule, dialect.rule), (.background, dialect.background),
      (.scenario, dialect.scenario), (.scenario, dialect.scenarioOutline), (.examples, dialect.examples),
    ]
    for (kind, keywords) in groups {
      for k in keywords where trimmed.hasPrefix(k + ":") {
        return (kind, k, TextUtil.trim(String(trimmed.dropFirst(k.count + 1))))
      }
    }
    return nil
  }

  func step(_ trimmed: String) -> StepMatch? {
    for k in dialect.stepKeywords where trimmed.hasPrefix(k) {
      return StepMatch(keyword: TextUtil.trim(k), category: dialect.category(of: k),
                       text: TextUtil.trim(String(trimmed.dropFirst(k.count))))
    }
    return nil
  }

  /// `@a @b # comment` → ["@a", "@b"]. Returns nil when a tag contains whitespace.
  func tags(_ trimmed: String) -> [String]? {
    var body = trimmed
    if let r = body.range(of: "\\s#", options: .regularExpression) { body = String(body[..<r.lowerBound]) }
    var out: [String] = []
    for item in body.components(separatedBy: "@") {
      var s = item
      while let l = s.unicodeScalars.last, TextUtil.isSpace(l) { s.unicodeScalars.removeLast() }
      if s.isEmpty { continue }
      if s.unicodeScalars.contains(where: TextUtil.isSpace) { return nil }
      out.append("@" + s)
    }
    return out
  }
}

struct MarkdownMatcher {
  var dialect: GherkinDialect

  /// Level of a Markdown ATX heading (1–6), or 0.
  static func headingLevel(_ trimmed: String) -> Int {
    let n = trimmed.prefix(while: { $0 == "#" }).count
    guard (1...6).contains(n) else { return 0 }
    guard let next = trimmed.dropFirst(n).first, next.isWhitespace else { return 0 }
    return n
  }

  func title(_ trimmed: String) -> (kind: TitleKind, keyword: String, name: String)? {
    let level = Self.headingLevel(trimmed)
    guard level > 0 else { return nil }
    let rest = String(trimmed.dropFirst(level + 1))
    var classic = ClassicMatcher(dialect: dialect).title(rest)
    // The reference matcher allows exactly one whitespace character between `#` and the keyword.
    if let first = rest.first, first.isWhitespace { classic = nil }
    return classic
  }

  /// A step is a list item whose text starts with a step keyword other than `*`.
  func step(_ trimmed: String) -> StepMatch? {
    guard let bullet = trimmed.first, bullet == "*" || bullet == "-" || bullet == "+" else { return nil }
    let rest = TextUtil.leftTrim(String(trimmed.dropFirst()))
    for k in dialect.stepKeywords where k != "* " && rest.hasPrefix(k) {
      var text = String(rest.dropFirst(k.count))
      if let r = text.range(of: "\\s*<!--.*?-->\\s*$", options: .regularExpression) { text.removeSubrange(r) }
      return StepMatch(keyword: TextUtil.trim(k), category: dialect.category(of: k), text: TextUtil.trim(text))
    }
    return nil
  }

  /// A line made only of backticked tags: `` `@a` `@b` ``.
  static func tags(_ trimmed: String) -> [String]? {
    guard trimmed.hasPrefix("`@") else { return nil }
    guard trimmed.range(of: "^(\\s*`@[^`]+`)+(\\s+#.*)?\\s*$", options: .regularExpression) != nil else { return nil }
    let re = try! NSRegularExpression(pattern: "`(@[^`]+)`")
    let ns = trimmed as NSString
    return re.matches(in: trimmed, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
  }

  /// Data/Examples table rows must be indented 2–5 spaces.
  static func isTableRow(_ raw: String) -> Bool {
    let n = TextUtil.indent(of: raw)
    return (2...5).contains(n) && TextUtil.leftTrim(raw).hasPrefix("|")
  }

  static func isSeparatorRow(_ cells: [String]) -> Bool {
    let filled = cells.filter { !$0.isEmpty }
    return !filled.isEmpty && filled.allSatisfy { $0.range(of: "^:?-+:?$", options: .regularExpression) != nil }
  }

  /// Returns the fence (three or more backticks) and info string opening a fenced block.
  static func fence(_ trimmed: String) -> (fence: String, info: String)? {
    let n = trimmed.prefix(while: { $0 == "`" }).count
    guard n >= 3 else { return nil }
    return (String(trimmed.prefix(n)), TextUtil.trim(String(trimmed.dropFirst(n))))
  }
}
