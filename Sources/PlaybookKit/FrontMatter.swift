// YAML front-matter and the "Notes for the agent" section of `.feature.md` files.
import Foundation
import UnderstudyCore
import Yams

struct SplitDocument {
  var frontMatter: String?     // YAML between the `---` lines
  var lines: [String]          // body; front-matter and notes lines are blanked so line numbers stay true
  var notes: String?
}

enum FrontMatter {
  static func split(_ text: String, syntax: GherkinSyntax, fileName: String) throws -> SplitDocument {
    var lines = TextUtil.lines(text)
    var yaml: String?
    if let first = lines.first, TextUtil.trim(first) == "---" {
      guard let end = lines.indices.dropFirst().first(where: { ["---", "..."].contains(TextUtil.trim(lines[$0])) }) else {
        throw UnderstudyError("parse", "\(fileName):1: front-matter is not closed with ---")
      }
      yaml = lines[1..<end].joined(separator: "\n")
      for i in 0...end { lines[i] = "" }
    }
    var notes: String?
    if syntax == .markdown { notes = extractNotes(&lines) }
    return SplitDocument(frontMatter: yaml, lines: lines, notes: notes)
  }

  /// Removes every `## Notes for the agent` section (up to the next heading of the same or a higher level).
  static func extractNotes(_ lines: inout [String]) -> String? {
    var sections: [String] = []
    var fence: String?
    var i = 0
    while i < lines.count {
      let t = TextUtil.trim(lines[i])
      if let f = fence {
        if t == f { fence = nil }
        i += 1
        continue
      }
      if let f = MarkdownMatcher.fence(t) { fence = f.fence; i += 1; continue }
      let level = MarkdownMatcher.headingLevel(t)
      guard level > 0, isNotesHeading(t) else { i += 1; continue }

      var end = i + 1
      var inner: String?
      while end < lines.count {
        let u = TextUtil.trim(lines[end])
        if let f = inner {
          if u == f { inner = nil }
        } else if let f = MarkdownMatcher.fence(u) {
          inner = f.fence
        } else {
          let l = MarkdownMatcher.headingLevel(u)
          if l > 0 && l <= level && !isNotesHeading(u) { break }
        }
        end += 1
      }
      // Tag lines directly above the next heading belong to that heading, not to the notes.
      var stop = end
      if end < lines.count {
        while stop > i + 1 {
          let u = TextUtil.trim(lines[stop - 1])
          if u.isEmpty || MarkdownMatcher.tags(u) != nil { stop -= 1 } else { break }
        }
      }
      let body = lines[(i + 1)..<stop].joined(separator: "\n").trimmingCharacters(in: .newlines)
      if !body.isEmpty { sections.append(body) }
      for j in i..<stop { lines[j] = "" }
      i = end
    }
    return sections.isEmpty ? nil : sections.joined(separator: "\n\n")
  }

  static func isNotesHeading(_ trimmed: String) -> Bool {
    trimmed.range(of: "^#{1,6}\\s+notes for the agent\\s*:?\\s*$", options: [.regularExpression, .caseInsensitive]) != nil
  }

  // MARK: decoding

  /// Scalars are taken as written (`007`, `true`, `Test1234!` stay exactly that).
  static func meta(yaml: String?, fileName: String) throws -> (meta: PlaybookMeta, keys: Set<String>) {
    var meta = PlaybookMeta(id: "")
    guard let yaml, !TextUtil.trim(yaml).isEmpty else { return (meta, []) }

    func fail(_ line: Int, _ message: String) -> UnderstudyError {
      UnderstudyError("parse", "\(fileName):\(line): \(message)")
    }

    let root: Node?
    do {
      root = try Yams.compose(yaml: yaml)
    } catch let e as YamlError {
      var line = 2
      var message = "\(e)"
      switch e {
      case let .scanner(_, problem, mark, _): line = mark.line + 1; message = problem
      case let .parser(_, problem, mark, _): line = mark.line + 1; message = problem
      case let .composer(_, problem, mark, _): line = mark.line + 1; message = problem
      default: break
      }
      throw fail(line, "invalid front-matter: \(message)")
    }
    guard let root else { return (meta, []) }
    guard let mapping = root.mapping else { throw fail(2, "front-matter must be a map of keys to values") }

    var keys = Set<String>()
    for (keyNode, value) in mapping {
      let line = (keyNode.mark?.line ?? 1) + 1
      guard let key = keyNode.scalar?.string else { throw fail(line, "front-matter keys must be plain strings") }
      keys.insert(key)
      switch key {
      case "id": meta.id = try scalar(value, key, line, fail)
      case "title": meta.title = try scalar(value, key, line, fail)
      case "source": meta.source = try scalar(value, key, line, fail)
      case "notes": meta.notes = try scalar(value, key, line, fail)
      case "app": meta.app = try stringMap(value, key, line, fail)
      case "data": meta.data = try stringMap(value, key, line, fail)
      case "tags": meta.tags = try stringList(value, key, line, fail)
      case "requires": meta.requires = try stringList(value, key, line, fail)
      case "provides": meta.provides = try stringList(value, key, line, fail)
      case "invalidates": meta.invalidates = try stringList(value, key, line, fail)
      case "env": meta.env = try scalar(value, key, line, fail)
      case "setup": meta.setup = try invocations(value, key, line, fail)
      case "teardown": meta.teardown = try invocations(value, key, line, fail)
      case "assertions": meta.assertions = try assertions(value, key, line, fail)
      case "tools":
        guard let map = value.mapping else { throw fail(line, "`tools` must be a map with `prefer` and `strict`") }
        for (k, v) in map {
          switch k.scalar?.string {
          case "prefer": meta.toolsPrefer = try stringList(v, "tools.prefer", line, fail)
          case "strict": meta.toolsStrict = try bool(v, "tools.strict", line, fail)
          default: throw fail(line, "unknown key `tools.\(k.scalar?.string ?? "?")` (use prefer, strict)")
          }
        }
      case "launch":
        guard let map = value.mapping else { throw fail(line, "`launch` must be a map with `args` and `env`") }
        for (k, v) in map {
          switch k.scalar?.string {
          case "args": meta.launchArguments = try stringList(v, "launch.args", line, fail)
          case "env": meta.launchEnvironment = try stringMap(v, "launch.env", line, fail)
          default: throw fail(line, "unknown key `launch.\(k.scalar?.string ?? "?")` (use args, env)")
          }
        }
      case "platforms":
        meta.platforms = try stringList(value, key, line, fail).map {
          guard let p = Platform(rawValue: $0.lowercased()) else { throw fail(line, "unknown platform \"\($0)\" (use ios or android)") }
          return p
        }
      case "stubs" where value.scalar == nil: meta.extra[key] = typedJSON(value)       // an answer's numbers must stay numbers
      default:
        meta.extra[key] = value.scalar?.string ?? json(value)
      }
    }
    for k in meta.app.keys where Platform(rawValue: k) == nil {
      throw fail(1, "unknown platform \"\(k)\" under app (use ios or android)")
    }
    if meta.platforms.isEmpty {
      meta.platforms = [Platform.ios, .android].filter { meta.app[$0.rawValue] != nil }
    }
    return (meta, keys)
  }

  private typealias Fail = (Int, String) -> UnderstudyError

  private static func isNull(_ n: Node) -> Bool {
    guard let s = n.scalar else { return false }
    return s.style == .plain && ["", "~", "null", "Null", "NULL"].contains(s.string)
  }

  private static func scalar(_ n: Node, _ key: String, _ line: Int, _ fail: Fail) throws -> String {
    guard let s = n.scalar else { throw fail(line, "`\(key)` must be a single value") }
    return isNull(n) ? "" : s.string
  }

  private static func stringList(_ n: Node, _ key: String, _ line: Int, _ fail: Fail) throws -> [String] {
    if isNull(n) { return [] }
    if let s = n.scalar { return [s.string] }
    guard let seq = n.sequence else { throw fail(line, "`\(key)` must be a list") }
    return try seq.map { try scalar($0, key, line, fail) }
  }

  private static func stringMap(_ n: Node, _ key: String, _ line: Int, _ fail: Fail) throws -> [String: String] {
    if isNull(n) { return [:] }
    guard let map = n.mapping else { throw fail(line, "`\(key)` must be a map of name: value") }
    var out: [String: String] = [:]
    for (k, v) in map {
      guard let name = k.scalar?.string else { throw fail(line, "`\(key)` keys must be plain strings") }
      out[name] = try scalar(v, "\(key).\(name)", (v.mark?.line).map { $0 + 1 } ?? line, fail)
    }
    return out
  }

  private static func bool(_ n: Node, _ key: String, _ line: Int, _ fail: Fail) throws -> Bool {
    switch try scalar(n, key, line, fail).lowercased() {
    case "true", "yes", "on": return true
    case "false", "no", "off", "": return false
    case let v: throw fail(line, "`\(key)` must be true or false, not \"\(v)\"")
    }
  }

  /// A value as written, or the JSON text of a list or map.
  private static func text(_ n: Node, _ key: String, _ line: Int, _ fail: Fail) throws -> String {
    n.scalar != nil ? try scalar(n, key, line, fail) : json(n)
  }

  /// `{ name: value }`; nested values are kept as JSON text.
  private static func argMap(_ n: Node, _ key: String, _ line: Int, _ fail: Fail) throws -> [String: String] {
    if isNull(n) { return [:] }
    guard let map = n.mapping else { throw fail(line, "`\(key)` must be a map of name: value") }
    var out: [String: String] = [:]
    for (k, v) in map {
      guard let name = k.scalar?.string else { throw fail(line, "`\(key)` keys must be plain strings") }
      out[name] = try text(v, "\(key).\(name)", line, fail)
    }
    return out
  }

  /// JSON literal text: plain numbers, booleans and null stay literals, everything else becomes a JSON string.
  static func jsonLiteral(_ n: Node) -> String {
    guard let s = n.scalar else { return json(n) }
    if s.style == .plain {
      let v = s.string
      if ["true", "false", "null"].contains(v) { return v }
      if v.range(of: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil { return v }
      if ["~", ""].contains(v) { return "null" }
    }
    let d = try? JSONSerialization.data(withJSONObject: s.string, options: [.fragmentsAllowed, .withoutEscapingSlashes])
    return d.map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
  }

  /// "2s", "500ms", "1m", "1.5" (seconds) -> seconds.
  static func seconds(_ raw: String) -> Double? {
    let t = raw.trimmingCharacters(in: .whitespaces).lowercased()
    for (suffix, factor) in [("ms", 0.001), ("s", 1.0), ("m", 60.0)] where t.hasSuffix(suffix) {
      if let v = Double(t.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)), v >= 0 { return v * factor }
    }
    return Double(t).flatMap { $0 >= 0 ? $0 : nil }
  }

  private static func invocations(_ n: Node, _ key: String, _ line: Int, _ fail: Fail) throws -> [ToolInvocation] {
    if isNull(n) { return [] }
    guard let seq = n.sequence else { throw fail(line, "`\(key)` must be a list of `{tool, args, when}` entries") }
    return try seq.map { item in
      let at = (item.mark?.line).map { $0 + 1 } ?? line
      guard let map = item.mapping else { throw fail(at, "each `\(key)` entry must be a map with `tool`") }
      var inv = ToolInvocation(tool: "")
      for (k, v) in map {
        switch k.scalar?.string {
        case "tool": inv.tool = try scalar(v, "\(key).tool", at, fail)
        case "args": inv.args = try argMap(v, "\(key).args", at, fail)
        case "when": inv.when = try scalar(v, "\(key).when", at, fail)
        case "device": throw fail(at, "`\(key)`: device actions are not supported here yet; use a tool")
        default: throw fail(at, "unknown key `\(k.scalar?.string ?? "?")` in `\(key)` (use tool, args, when)")
        }
      }
      guard !inv.tool.isEmpty else { throw fail(at, "a `\(key)` entry has no `tool`") }
      return inv
    }
  }

  private static func assertions(_ n: Node, _ key: String, _ line: Int, _ fail: Fail) throws -> [String: TypedAssertion] {
    if isNull(n) { return [:] }
    guard let map = n.mapping else { throw fail(line, "`assertions` must be a map of id: { tool, args, expect } or { judge }") }
    var out: [String: TypedAssertion] = [:]
    for (k, v) in map {
      let at = (k.mark?.line).map { $0 + 1 } ?? line
      guard let id = k.scalar?.string, !id.isEmpty else { throw fail(at, "`assertions` ids must be plain strings") }
      guard let body = v.mapping else { throw fail(at, "assertion `\(id)` must be a map") }
      var a = TypedAssertion()
      for (bk, bv) in body {
        let name = bk.scalar?.string ?? "?"
        switch name {
        case "tool": a.tool = try scalar(bv, "assertions.\(id).tool", at, fail)
        case "args": a.args = try argMap(bv, "assertions.\(id).args", at, fail)
        case "expect":
          guard let e = bv.mapping else { throw fail(at, "`assertions.\(id).expect` must be a map of \"$.path\": value") }
          for (ek, ev) in e {
            guard let path = ek.scalar?.string else { throw fail(at, "`assertions.\(id).expect` keys must be paths like \"$.status\"") }
            a.expect[path] = jsonLiteral(ev)
          }
        case "retry":
          guard let r = bv.mapping else { throw fail(at, "`assertions.\(id).retry` must be { every, for }") }
          for (rk, rv) in r {
            let raw = try scalar(rv, "assertions.\(id).retry", at, fail)
            guard let secs = seconds(raw) else { throw fail(at, "`assertions.\(id).retry`: \"\(raw)\" is not a duration like 2s or 500ms") }
            switch rk.scalar?.string {
            case "every": a.retryEverySeconds = secs
            case "for": a.retryForSeconds = secs
            default: throw fail(at, "unknown key in `assertions.\(id).retry` (use every, for)")
            }
          }
        case "judge": a.judge = try scalar(bv, "assertions.\(id).judge", at, fail)
        case "advisory": a.advisory = try bool(bv, "assertions.\(id).advisory", at, fail)
        default: throw fail(at, "unknown key `\(name)` in assertion `\(id)` (use tool, args, expect, retry, judge, advisory)")
        }
      }
      if (a.tool == nil) == (a.judge == nil) { throw fail(at, "assertion `\(id)` needs either `tool` or `judge`") }
      if a.judge != nil, !a.expect.isEmpty || !a.args.isEmpty { throw fail(at, "assertion `\(id)`: a `judge` check takes no `args` or `expect`") }
      out[id] = a
    }
    return out
  }

  /// As `json`, but plain numbers, true, false and null keep their type.
  private static func typedJSON(_ n: Node) -> String {
    if let m = n.mapping { return "{" + m.map { key, v in jsonText(key.scalar?.string ?? "") + ":" + typedJSON(v) }.joined(separator: ",") + "}" }
    if let s = n.sequence { return "[" + s.map(typedJSON).joined(separator: ",") + "]" }
    return jsonLiteral(n)
  }
  private static func jsonText(_ s: String) -> String {
    (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
  }

  private static func json(_ node: Node) -> String {
    func plain(_ n: Node) -> Any {
      if let m = n.mapping {
        return Dictionary(m.map { ($0.key.scalar?.string ?? "", plain($0.value)) }, uniquingKeysWith: { _, b in b })
      }
      if let s = n.sequence { return s.map(plain) }
      return n.scalar?.string ?? ""
    }
    let data = try? JSONSerialization.data(withJSONObject: plain(node), options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
    return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
  }

  // MARK: encoding

  static func render(_ meta: PlaybookMeta) -> String {
    var out = "---\n"
    out += "id: \(quote(meta.id))\n"
    if let t = meta.title { out += "title: \(quote(t))\n" }
    if !meta.app.isEmpty {
      out += "app:\n"
      for k in meta.app.keys.sorted(by: >) { out += "  \(quote(k)): \(quote(meta.app[k]!))\n" }  // ios first
    }
    func list(_ key: String, _ values: [String]) {
      if !values.isEmpty { out += "\(key): [\(values.map(quote).joined(separator: ", "))]\n" }
    }
    list("platforms", meta.platforms.map(\.rawValue))
    list("tags", meta.tags)
    list("requires", meta.requires)
    list("provides", meta.provides)
    if !meta.data.isEmpty {
      out += "data:\n"
      for k in meta.data.keys.sorted() { out += "  \(quote(k)): \(quote(meta.data[k]!))\n" }
    }
    if let s = meta.source { out += "source: \(quote(s))\n" }
    if let v = meta.invalidates, !v.isEmpty { out += "invalidates: [\(v.map(quote).joined(separator: ", "))]\n" }
    if let e = meta.env { out += "env: \(quote(e))\n" }
    func flow(_ m: [String: String]) -> String { "{" + m.keys.sorted().map { "\(quote($0)): \(quote(m[$0]!))" }.joined(separator: ", ") + "}" }
    func calls(_ key: String, _ list: [ToolInvocation]?) {
      guard let list, !list.isEmpty else { return }
      out += "\(key):\n"
      for c in list {
        out += "  - tool: \(quote(c.tool))\n"
        if !c.args.isEmpty { out += "    args: \(flow(c.args))\n" }
        if let w = c.when { out += "    when: \(quote(w))\n" }
      }
    }
    calls("setup", meta.setup)
    calls("teardown", meta.teardown)
    if let a = meta.assertions, !a.isEmpty {
      out += "assertions:\n"
      func secs(_ s: Double) -> String { s == s.rounded() ? "\(Int(s))s" : "\(Int((s * 1000).rounded()))ms" }
      for id in a.keys.sorted() {
        let t = a[id]!
        out += "  \(quote(id)):\n"
        if let tool = t.tool { out += "    tool: \(quote(tool))\n" }
        if !t.args.isEmpty { out += "    args: \(flow(t.args))\n" }
        if !t.expect.isEmpty {
          // Values are JSON literal text, which is valid YAML as it stands.
          out += "    expect: {" + t.expect.keys.sorted().map { "\(quote($0)): \(t.expect[$0]!)" }.joined(separator: ", ") + "}\n"
        }
        if t.retryEverySeconds != nil || t.retryForSeconds != nil {
          out += "    retry: {" + [t.retryEverySeconds.map { "every: \(secs($0))" }, t.retryForSeconds.map { "for: \(secs($0))" }]
            .compactMap { $0 }.joined(separator: ", ") + "}\n"
        }
        if let j = t.judge { out += "    judge: \(quote(j))\n" }
        if t.advisory { out += "    advisory: true\n" }
      }
    }
    if meta.toolsPrefer != nil || meta.toolsStrict != nil {
      out += "tools: {" + [meta.toolsPrefer.map { "prefer: [\($0.map(quote).joined(separator: ", "))]" }, meta.toolsStrict.map { "strict: \($0)" }]
        .compactMap { $0 }.joined(separator: ", ") + "}\n"
    }
    if meta.launchArguments != nil || meta.launchEnvironment != nil {
      out += "launch: {" + [meta.launchArguments.map { "args: [\($0.map(quote).joined(separator: ", "))]" }, meta.launchEnvironment.map { "env: \(flow($0))" }]
        .compactMap { $0 }.joined(separator: ", ") + "}\n"
    }
    for k in meta.extra.keys.sorted() { out += "\(quote(k)): \(quote(meta.extra[k]!))\n" }
    out += "---\n"
    return out
  }

  static func quote(_ s: String) -> String {
    let reserved = ["", "true", "false", "null", "yes", "no", "on", "off", "~"]
    if s.range(of: "^[A-Za-z_][A-Za-z0-9_./-]*$", options: .regularExpression) != nil && !reserved.contains(s.lowercased()) {
      return s
    }
    var out = "\""
    for c in s.unicodeScalars {
      switch c {
      case "\"": out += "\\\""
      case "\\": out += "\\\\"
      case "\n": out += "\\n"
      case "\r": out += "\\r"
      case "\t": out += "\\t"
      default:
        if c.value < 0x20 { out += String(format: "\\x%02X", c.value) } else { out.unicodeScalars.append(c) }
      }
    }
    return out + "\""
  }
}
