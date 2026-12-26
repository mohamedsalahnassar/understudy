// Maestro flows (YAML) -> draft playbooks. One playbook per flow; `runFlow` files are inlined where they are used.
//
// Maestro matches texts and ids as regular expressions over the whole string. A step quotes a literal, so a pattern is
// only converted when it is a literal, or a literal with `.*` at its ends (the phrasebook matches whole words anyway).
import Foundation
import UnderstudyCore
import Yams

public enum MaestroImporter {
  public static func importSuite(at url: URL, target: ImportTarget, platformGiven: Bool, env: [String: String] = [:]) throws -> SuiteImport {
    let root = ImportFiles.root(of: url)
    let files = try ImportFiles.list(url, extensions: ["yaml", "yml"])
    var out = SuiteImport(format: "maestro")
    var flows: [(URL, MaestroFlow)] = []
    var used = Set<String>()
    for file in files {
      do {
        guard let flow = try MaestroFlow(file: file) else { out.helperFiles.append(CucumberImporter.relative(file, to: root)); continue }
        out.parsedFiles += 1
        flows.append((file, flow))
        used.formUnion(flow.references(from: file))
      } catch { out.failedFiles.append("\(CucumberImporter.relative(file, to: root)): \(error)") }
    }
    if flows.isEmpty, out.failedFiles.isEmpty { throw UnderstudyError("import", "no Maestro flow (a YAML file with `---` and a list of commands) in \(url.lastPathComponent)") }
    for (file, flow) in flows {
      if files.count > 1, used.contains(file.path) { out.helperFiles.append(CucumberImporter.relative(file, to: root)); continue }
      out.playbooks.append(draft(file, flow, root: root, target: target, platformGiven: platformGiven, env: env))
    }
    if !platformGiven, target.app.isEmpty {
      out.warnings.append("no platform given: steps that run on one platform only are left as TODOs. Use --platform ios or --platform android.")
    }
    return out
  }

  private static func draft(_ file: URL, _ flow: MaestroFlow, root: URL, target: ImportTarget, platformGiven: Bool, env: [String: String]) -> ImportedPlaybook {
    let name = ImportFiles.name(file, under: root)
    var meta = PlaybookMeta(id: ImportFiles.id(name), app: target.app, tags: flow.tags)
    let single = platformGiven || target.app.count == 1
    if meta.app.isEmpty, let id = flow.appId, !id.contains("${") {
      for p in single ? [target.platform] : [.ios, .android] { meta.app[p.rawValue] = id }
    }
    meta.platforms = [Platform.ios, .android].filter { meta.app[$0.rawValue] != nil }
    let title = flow.name ?? (file.lastPathComponent as NSString).deletingPathExtension.replacingOccurrences(of: "[-_]+", with: " ", options: .regularExpression)
    meta.title = title
    let b = DraftBuilder(meta: meta, featureName: title)
    b.scenarios = [.init(name: title)]
    var w = Walker(b: b, root: root, appId: flow.appId, platform: single ? target.platform : nil)
    w.run(flow.commands, file: file, env: flow.env.merging(env) { $1 }, stack: [file.path], blocked: nil)
    return b.finish(name: name, source: CucumberImporter.relative(file, to: CucumberImporter.projectRoot(of: file)))
  }

  // MARK: text patterns

  enum Literal: Equatable {
    case exact(String)                   // the pattern is this text
    case approximate(String, String)     // text, and what it leaves out
    case none(String)                    // why not
  }

  static func literal(_ pattern: String) -> Literal {
    var s = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
    for flag in ["(?i)", "(?s)"] where s.hasPrefix(flag) { s = String(s.dropFirst(4)) }
    if s.hasPrefix("^") { s = String(s.dropFirst()) }
    if s.hasSuffix("$"), !s.hasSuffix("\\$") { s = String(s.dropLast()) }
    while s.hasPrefix(".*") { s = String(s.dropFirst(2)) }
    while s.hasSuffix(".*"), !s.hasSuffix("\\.*") { s = String(s.dropLast(2)) }
    s = s.trimmingCharacters(in: .whitespaces)
    if s.isEmpty { return .none("the pattern matches any text: \(pattern)") }
    var out = "", wildcard = false
    let c = Array(s)
    var i = 0
    while i < c.count {
      switch c[i] {
      case "\\":
        guard i + 1 < c.count, !c[i + 1].isLetter, !c[i + 1].isNumber else { return .none("a regular expression, not a text: \(pattern)") }
        out.append(c[i + 1]); i += 1
      case "*", "+", "|", "[", "]", "{", "}", "(", ")", "^", "$":
        // `(optional)` and the like are valid both as text and as a pattern; only plain groups without operators are text.
        return .none("a regular expression, not a text: \(pattern)")
      case "?":
        // "Delete post?" is the usual spelling of a literal question; Maestro also accepts the text itself.
        if i + 1 < c.count, c[i + 1] != " " { return .none("a regular expression, not a text: \(pattern)") }
        out.append("?")
      case ".":
        let next = i + 1 < c.count ? c[i + 1] : " "
        if next == " " || next == "." || i > 0 && c[i - 1] == "." || next.isNumber && i > 0 && c[i - 1].isNumber { out.append(".") }
        else { out.append("."); wildcard = true }
      default: out.append(c[i])
      }
      i += 1
    }
    return wildcard ? .approximate(out, "`.` matches any character in Maestro; check that it is a full stop in the app: \(pattern)") : .exact(out)
  }

  // MARK: commands

  private struct Walker {
    let b: DraftBuilder
    let root: URL
    let appId: String?
    let platform: Platform?
    var focused: String?            // the last thing tapped: where inputText goes
    var filled: String?             // the field typed into since it was tapped; more text is appended to it
    var started = false

    init(b: DraftBuilder, root: URL, appId: String?, platform: Platform?) {
      self.b = b; self.root = root; self.appId = appId; self.platform = platform
    }

    mutating func emit(_ c: MaestroCommand, _ file: URL, _ pieces: [ImportPiece]) {
      b.scenarios[0].entries.append(.init(source: c.text, location: "\(CucumberImporter.relative(file, to: root)):\(c.line)", pieces: pieces))
    }

    /// `blocked`: the steps only run under a condition a playbook cannot express; each becomes a TODO.
    mutating func run(_ commands: [MaestroCommand], file: URL, env: [String: String], stack: [String], blocked: String?) {
      for c in commands {
        switch c.name {
        case "runFlow": nested(c, file, env, stack, blocked)
        case "retry":
          // A step that needs a retry is a flake, and the run should show it.
          run(children(c, file, env, stack, blocked), file: source(c, file), env: variables(c, env), stack: stack, blocked: blocked)
        case "repeat":
          let body = c.map["commands"].map(MaestroCommand.list) ?? []
          let times = c.map["times"]?.scalar.flatMap { Int(substitute($0.string, env)) }
          if c.map["while"] == nil, let times, (1...10).contains(times) {
            for _ in 0..<times { run(body, file: file, env: env, stack: stack, blocked: blocked) }
          } else {
            run(body, file: file, env: env, stack: stack, blocked: blocked ?? "a loop has no playbook form: repeat \(c.map["while"].map { "while \(MaestroCommand.flat($0))" } ?? "\(times.map(String.init) ?? "?") times")")
          }
        default:
          if blocked != nil || c.map["optional"]?.scalar?.string == "true" { focused = nil }      // it may have moved the focus
          if let blocked { emit(c, file, [.todo(blocked, check: c.isCheck)]); continue }
          if c.map["optional"]?.scalar?.string == "true" {
            emit(c, file, [.todo("optional command: the flow goes on when it fails", check: false)]); continue
          }
          let found = convert(c, env)
          emit(c, file, found)
        }
      }
    }

    private func source(_ c: MaestroCommand, _ file: URL) -> URL {
      c.file.map { file.deletingLastPathComponent().appendingPathComponent($0).standardizedFileURL } ?? file
    }
    private func variables(_ c: MaestroCommand, _ env: [String: String]) -> [String: String] {
      (c.map["env"]?.mapping).map { m in
        m.reduce(into: env) { acc, p in if let k = p.key.scalar?.string, let v = p.value.scalar?.string { acc[k] = substitute(v, env) } }
      } ?? env
    }
    private mutating func children(_ c: MaestroCommand, _ file: URL, _ env: [String: String], _ stack: [String], _ blocked: String?) -> [MaestroCommand] {
      if let list = c.map["commands"] { return MaestroCommand.list(list) }
      guard c.file != nil else { emit(c, file, [.todo("a block without commands", check: false)]); return [] }
      let url = source(c, file)
      guard let flow = try? MaestroFlow(file: url) else { emit(c, file, [.todo("sub-flow not found or not readable: \(c.file!)", check: true)]); return [] }
      return flow.commands
    }

    private mutating func nested(_ c: MaestroCommand, _ file: URL, _ env: [String: String], _ stack: [String], _ blocked: String?) {
      var blocked = blocked
      if blocked == nil, let when = c.map["when"]?.mapping {
        for (key, value) in when {
          let k = key.scalar?.string ?? "", text = substitute(MaestroCommand.flat(value), env)
          if k == "platform" {
            if let platform {
              if text.lowercased() != platform.rawValue { emit(c, file, [.runtime("only runs on \(text)")]); return }
            } else { blocked = "only runs on one platform: \(text)" }
          } else if k == "true", let known = Self.constant(value.scalar?.string ?? "", env) {
            if !known { emit(c, file, [.runtime("its condition is false here: \(text)")]); return }
          } else if k == "true", ["true", "false"].contains(text.lowercased()) {
            if text.lowercased() == "false" { emit(c, file, [.runtime("its condition is false here")]); return }
          } else { blocked = "only runs under a condition: \(k) \(text)" }
        }
      }
      let url = source(c, file)
      if c.file != nil {
        if stack.contains(url.path) || stack.count > 12 { emit(c, file, [.todo("a sub-flow that runs itself: \(c.file!)", check: true)]); return }
      }
      var inner = variables(c, env)
      if c.file != nil, let flow = try? MaestroFlow(file: url) { inner = flow.env.merging(inner) { $1 } }
      run(children(c, file, env, stack, blocked), file: url, env: inner, stack: c.file == nil ? stack : stack + [url.path], blocked: blocked)
    }

    /// `${NAME == 'value'}` for a name the flow itself sets.
    private static func constant(_ s: String, _ env: [String: String]) -> Bool? {
      guard let re = try? NSRegularExpression(pattern: "^\\$\\{\\s*([A-Za-z_]\\w*)\\s*(===?|!==?)\\s*['\"]([^'\"]*)['\"]\\s*\\}$") else { return nil }
      let ns = s as NSString
      guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)), let v = env[ns.substring(with: m.range(at: 1))], !v.contains("${") else { return nil }
      return (v == ns.substring(with: m.range(at: 3))) == ns.substring(with: m.range(at: 2)).hasPrefix("=")
    }

    private func substitute(_ s: String, _ env: [String: String]) -> String {
      var out = s
      for _ in 0..<3 {
        for (k, v) in env where out.contains("${\(k)}") { out = out.replacingOccurrences(of: "${\(k)}", with: v) }
      }
      return out
    }

    /// `${…}` that is still there: a plain name is a value for the run to supply, anything else is JavaScript.
    private func resolve(_ s: String, _ env: [String: String]) -> (text: String, problem: String?, needsValue: Bool) {
      let t = substitute(s, env)
      guard t.contains("${") else { return (t, nil, false) }
      if t.range(of: "^\\$\\{[A-Za-z_]\\w*\\}$", options: .regularExpression) != nil {
        return (b.external(String(t.dropFirst(2).dropLast())), nil, true)
      }
      return (t, "a JavaScript expression: \(t)", false)
    }

    private func supply(_ text: String) -> ImportPiece {
      .todo("a value from the environment: supply \(text) with --data, or set it in front-matter `data`", check: false)
    }

    // MARK: selectors

    private enum Target { case ok(String, isId: Bool, rest: [ImportPiece]); case bad(ImportPiece) }

    private func target(_ node: Node?, _ env: [String: String], check: Bool) -> Target {
      var map: [String: Node] = [:]
      var plain: String?
      if let m = node?.mapping { for (k, v) in m { map[k.scalar?.string ?? ""] = v } } else { plain = node?.scalar?.string }
      if let e = map["element"] { return target(e, env, check: check) }
      let id = map["id"]?.scalar?.string
      guard let raw = id ?? plain ?? map["text"]?.scalar?.string else {
        return .bad(.todo(map["point"] != nil ? "a tap at screen coordinates" : "an element described without text or id: \(node.map(MaestroCommand.flat) ?? "nothing")", check: check))
      }
      let value = resolve(raw, env)
      if let p = value.problem { return .bad(.todo(p, check: check)) }
      var rest: [ImportPiece] = value.needsValue ? [supply(value.text)] : []
      let text: String
      if value.needsValue { text = value.text } else {
        switch MaestroImporter.literal(value.text) {
        case let .exact(t): text = t
        case let .approximate(t, why):
          text = t
          // Ids such as `com.app:id/name` contain no wildcard in practice.
          if id == nil { rest.append(.todo(why, check: check)) }
        case let .none(why): return .bad(.todo(why, check: check))
        }
      }
      let mechanics: Set<String> = ["id", "text", "retryTapIfNoChange", "waitToSettleTimeoutMs", "label", "optional", "timeout", "repeat", "delay",
                                    "direction", "speed", "visibilityPercentage", "centerElement", "commands", "waitUntilVisible"]
      let extra = map.keys.filter { !mechanics.contains($0) }.sorted()
      for k in extra {
        let v = MaestroCommand.flat(map[k]!)
        if k == "index", let n = Int(substitute(v, env)), n > 0 { return .bad(.todo("picks an element by position: index \(n)", check: check)) }
        rest.append(.todo("the selector also says `\(k)`: \(v)", check: check))
      }
      if id != nil, let t = map["text"]?.scalar?.string, !check { rest.append(.todo("the selector also says `text`: \(t)", check: check)) }
      guard let q = b.quoted(text) else { return .bad(.todo("a step cannot quote this text: \(text)", check: check)) }
      return .ok(q, isId: id != nil, rest: rest)
    }

    private func looksLikeInput(_ target: String) -> Bool {
      target.range(of: "input|field|text|email|e-mail|user|passw|search|query|name|url|omnibar|address|code|phone|title|edit|message|comment|handle|birth",
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    private mutating func convert(_ c: MaestroCommand, _ env: [String: String]) -> [ImportPiece] {
      func scalar(_ key: String) -> String? { (c.map[key]?.scalar?.string ?? (c.map.isEmpty ? c.value?.scalar?.string : nil)).map { substitute($0, env) } }
      switch c.name {
      case "launchApp":
        var out: [ImportPiece] = []
        if let other = scalar("appId"), let appId, other != substitute(appId, env), !other.contains("${") { return [.todo("launches another app: \(other)", check: false)] }
        let clears = scalar("clearState") == "true" || scalar("clearKeychain") == "true"
        out.append(.step(.context, "the app is launched"))
        if clears {
          if started { out.append(.todo("clears the app's data in the middle of the flow", check: false)) } else { b.meta.extra["reset"] = "perScenario" }
        }
        if c.map["arguments"] != nil || c.map["launchArguments"] != nil { out.append(.todo("launch arguments cannot be passed: \(MaestroCommand.flat(c.map["arguments"] ?? c.map["launchArguments"]!))", check: false)) }
        if let p = c.map["permissions"] { out.append(.todo("sets permissions: \(MaestroCommand.flat(p))", check: false)) }
        if scalar("stopApp") == "false" { out.append(.todo("brings the app to the front without restarting it", check: false)) }
        started = true
        focused = nil
        return out
      case "tapOn":
        started = true
        let t = target(c.value, env, check: false)
        guard case let .ok(q, _, rest) = t else { focused = nil; if case let .bad(p) = t { return [p] }; return [] }
        if focused != q { filled = nil }
        focused = q
        let times = scalar("repeat").flatMap(Int.init).map { max(1, min($0, 5)) } ?? 1
        return Array(repeating: .step(.action, "I tap \(q)"), count: times) + rest
      case "inputText":
        started = true
        guard let raw = scalar("text") else { return [.todo("no text to enter", check: false)] }
        let value = resolve(raw, env)
        if let p = value.problem { return [.todo(p, check: false)] }
        guard let field = focused, looksLikeInput(field) else {
          return [.todo("types into whatever has the focus: name the field to enter \(b.quoted(value.text) ?? value.text)", check: false)]
        }
        if !value.needsValue, DraftBuilder.namesASecret(field) { b.secret(value.text, hint: field) }
        guard let q = b.quoted(value.text) else { return [.todo("a step cannot quote this text: \(value.text)", check: false)] }
        let appends = filled == field
        filled = field
        return [.step(.action, "I enter \(q) into the \(field) field")] + (appends ? [.todo("adds to the text typed before; the step replaces it", check: false)] : []) + (value.needsValue ? [supply(value.text)] : [])
      case "eraseText":
        filled = nil
        guard let field = focused, looksLikeInput(field) else { return [.todo("erases whatever has the focus: name the field", check: false)] }
        return [.step(.action, "I clear the \(field) field")] + (c.value?.scalar.flatMap { Int($0.string) } == nil ? [] : [.todo("erases a number of characters, not the whole field: \(MaestroCommand.flat(c.value!))", check: false)])
      case "assertVisible", "assertNotVisible", "extendedWaitUntil":
        started = true
        var node = c.value, seen = c.name != "assertNotVisible"
        if c.name == "extendedWaitUntil" {
          if let n = c.map["notVisible"] { node = n; seen = false } else { node = c.map["visible"] }
        }
        let t = target(node, env, check: true)
        guard case let .ok(q, isId, rest) = t else { if case let .bad(p) = t { return [p] }; return [] }
        var out: [ImportPiece] = []
        if isId, seen, let text = node?.mapping?["text"]?.scalar?.string, case let .exact(words) = MaestroImporter.literal(substitute(text, env)), let w = b.quoted(words) {
          out.append(.step(.outcome, "the \(q) should contain \(w)"))
        } else if isId, node?.mapping?["text"] != nil {
          return [.todo("the selector also says `text`: \(MaestroCommand.flat(node!))", check: true)]
        } else { out.append(.step(.outcome, seen ? "I should see \(q)" : "I should not see \(q)")) }
        if let ms = scalar("timeout").flatMap(Double.init), ms > 10_000 { out.append(.todo("waits longer than a check does: \(Int(ms / 1000)) s", check: false)) }
        return out + rest
      case "scrollUntilVisible":
        let t = target(c.map["element"], env, check: true)
        guard case let .ok(q, _, rest) = t else { if case let .bad(p) = t { return [p] }; return [] }
        let d = (scalar("direction") ?? "DOWN").lowercased()
        guard ["up", "down"].contains(d) else { return [.todo("scrolls sideways until something appears: \(d)", check: true)] }
        return [.step(.action, "I scroll \(d)"), .step(.outcome, "I should see \(q)"), .todo("scrolls until it finds the element; the step scrolls once", check: false)] + rest
      case "scroll": return [.step(.action, "I scroll down")]
      case "swipe":
        if c.map["from"] != nil { return [.todo("a swipe that starts on an element", check: false)] }
        if let d = scalar("direction")?.lowercased(), ["up", "down", "left", "right"].contains(d) { return [.step(.action, "I swipe \(d)")] }
        if let a = scalar("start").flatMap(Self.percent), let z = scalar("end").flatMap(Self.percent) {
          let dx = z.0 - a.0, dy = z.1 - a.1
          let d = abs(dx) > abs(dy) ? (dx < 0 ? "left" : "right") : (dy < 0 ? "up" : "down")
          return [.step(.action, "I swipe \(d)"), .todo("the swipe has its own start and end: \(MaestroCommand.flat(c.value!))", check: false)]
        }
        return [.todo("a swipe between screen coordinates", check: false)]
      case "back": return [.step(.action, "I go back")]
      case "pressKey":
        let key = scalar("key") ?? ""
        focused = nil                // Enter may move on to the next field
        return key.lowercased() == "back" ? [.step(.action, "I go back")] : [.todo("presses a key: \(key)", check: false)]
      case "waitForAnimationToEnd": return [.runtime("the runtime waits for the screen to settle")]
      case "hideKeyboard": return [.runtime("the runtime handles the keyboard")]
      case "takeScreenshot", "startRecording", "stopRecording": return [.runtime("every step keeps a screenshot")]
      case "evalScript", "runScript": return [.todo("runs a script: \(scalar("file") ?? MaestroCommand.flat(c.value ?? Node("")))", check: false)]
      case "assertTrue", "assertWithAI", "assertNoDefectsWithAI", "assertScreenshot", "assertCondition": return [.todo("no playbook form for \(c.name)", check: true)]
      default: return [.todo("no playbook form for \(c.name)", check: c.name.hasPrefix("assert"))]
      }
    }

    private static func percent(_ s: String) -> (Double, Double)? {
      let p = s.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: " %"))) }
      return p.count == 2 ? (p[0], p[1]) : nil
    }
  }
}

struct MaestroCommand {
  var name: String
  var value: Node?
  var map: [String: Node] = [:]     // the command's options, when it has any
  var line: Int
  var text: String

  /// A sub-flow or script file: `runFlow: x.yaml` or `runFlow: {file: x.yaml}`.
  var file: String? { map["file"]?.scalar?.string ?? (["runFlow", "retry"].contains(name) ? value?.scalar?.string : nil) }
  var isCheck: Bool { name.hasPrefix("assert") || name == "extendedWaitUntil" || name == "scrollUntilVisible" }

  static func list(_ node: Node) -> [MaestroCommand] {
    (node.sequence.map(Array.init) ?? []).map { n in
      let line = n.mark?.line ?? 0
      if let s = n.scalar { return MaestroCommand(name: s.string, line: line, text: s.string) }
      guard let m = n.mapping, let first = m.first(where: { $0.key.scalar?.string != "label" }) else { return MaestroCommand(name: "?", value: n, line: line, text: flat(n)) }
      var c = MaestroCommand(name: first.key.scalar?.string ?? "?", value: first.value, line: first.key.mark?.line ?? line, text: flat(n))
      if c.name == "action", let old = first.value.scalar?.string { c.name = old; c.value = nil }      // `- action: back`
      if let options = first.value.mapping { for (k, v) in options { c.map[k.scalar?.string ?? ""] = v } }
      return c
    }
  }

  /// One-line rendering for excerpts.
  static func flat(_ n: Node) -> String {
    if let s = n.scalar { return s.string }
    if let q = n.sequence { return "[" + q.map(flat).joined(separator: ", ") + "]" }
    let parts = n.mapping.map { m in m.map { "\(flat($0.key)): \($0.value.mapping == nil ? flat($0.value) : "{\(flat($0.value))}")" } } ?? []
    return parts.joined(separator: ", ")
  }
}

struct MaestroFlow {
  var appId: String?, name: String?, tags: [String] = [], env: [String: String] = [:]
  var commands: [MaestroCommand]

  /// nil for YAML that is not a flow (a workspace `config.yaml`).
  init?(file: URL) throws {
    let text: String
    do { text = try String(contentsOf: file, encoding: .utf8) } catch { throw UnderstudyError("import", "cannot read it") }
    let documents: [Node]
    do { documents = Array(try Yams.compose_all(yaml: text)) } catch { throw UnderstudyError("import", "not valid YAML: \("\(error)".components(separatedBy: "\n").first ?? "")") }
    guard let body = documents.last(where: { $0.sequence != nil }) else {
      if documents.contains(where: { $0.mapping?["appId"] != nil }) { throw UnderstudyError("import", "a flow without commands") }
      return nil
    }
    commands = MaestroCommand.list(body)
    if let head = documents.first?.mapping {
      appId = head["appId"]?.scalar?.string
      name = head["name"]?.scalar?.string
      tags = head["tags"]?.sequence?.compactMap { $0.scalar?.string.replacingOccurrences(of: "[^A-Za-z0-9_.-]+", with: "-", options: .regularExpression) } ?? []
      for (k, v) in head["env"]?.mapping ?? Node.Mapping([]) { if let k = k.scalar?.string, let v = v.scalar?.string { env[k] = v } }
    }
  }

  func references(from file: URL) -> Set<String> {
    var out = Set<String>()
    func visit(_ list: [MaestroCommand]) {
      for c in list {
        if c.name != "runScript", let f = c.file { out.insert(file.deletingLastPathComponent().appendingPathComponent(f).standardizedFileURL.path) }
        if let inner = c.map["commands"] { visit(MaestroCommand.list(inner)) }
      }
    }
    visit(commands)
    return out
  }
}
