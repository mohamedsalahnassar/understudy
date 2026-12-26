// What the engine needs around the tool catalogue — placeholders, arguments, expectations, the session cache.
import Foundation
import PlaybookKit
import ToolKit
import UnderstudyCore

/// Foundation has a `Predicate` too; inside the engine the name means the playbook one.
typealias Predicate = UnderstudyCore.Predicate

/// The tools a run may use, and how to reach the rest of its suite.
public struct ToolAccess: @unchecked Sendable {
  public var catalog: ToolCatalog?
  /// Why there is no catalogue (no `.suite/tools.yaml`, a bad file). Only matters when the playbook needs a tool.
  public var problem: String?
  /// Called once the run folder exists, with `<run dir>/tools.jsonl`.
  public var setAuditFile: (@Sendable (URL) -> Void)?
  public var recipes: [String: PrerequisiteRecipe]
  public var recipeProblem: String?
  /// The folder that holds `.suite/` (else the playbook's folder): provider playbooks are looked for below it.
  public var suiteRoot: URL?
  /// Stops tool servers the catalogue started (MCP over stdio).
  public var shutdown: (@Sendable () async -> Void)?

  public init(catalog: ToolCatalog? = nil, problem: String? = nil, setAuditFile: (@Sendable (URL) -> Void)? = nil,
              recipes: [String: PrerequisiteRecipe] = [:], recipeProblem: String? = nil, suiteRoot: URL? = nil) {
    self.catalog = catalog; self.problem = problem; self.setAuditFile = setAuditFile; self.recipes = recipes
    self.recipeProblem = recipeProblem; self.suiteRoot = suiteRoot
  }

  /// Nothing: runs that use no tools behave exactly as before.
  public static let none = ToolAccess()

  /// Finds `.suite/tools.yaml` and `.suite/prerequisites.yaml` walking up from the playbook, as `run` does.
  public static func discover(for playbook: Playbook, request: RunRequest) -> ToolAccess {
    let folder = URL(fileURLWithPath: playbook.path).deletingLastPathComponent()
    var access = ToolAccess()
    let options = ToolCatalogOptions(toolsFile: request.toolsPath.map { URL(fileURLWithPath: $0) }, searchFrom: folder,
                                     environment: request.toolEnvironment, playbookEnvironment: playbook.meta.env,
                                     approvals: request.approvedTools ?? [], traceparent: Trace.runParent)
    do {
      let c = try SuiteToolCatalog.discover(options)
      access.catalog = c
      access.setAuditFile = { url in c.auditURL = url }
      access.shutdown = { await c.shutdown() }
      access.suiteRoot = c.configFile.deletingLastPathComponent().deletingLastPathComponent()
    } catch { access.problem = (error as? UnderstudyError)?.message ?? "\(error)" }
    if let f = PrerequisiteRecipes.find(from: folder) {
      do { access.recipes = try PrerequisiteRecipes.load(f) } catch { access.recipeProblem = (error as? UnderstudyError)?.message ?? "\(error)" }
      access.suiteRoot = access.suiteRoot ?? f.deletingLastPathComponent().deletingLastPathComponent()
    }
    if access.suiteRoot == nil { access.suiteRoot = folder }
    return access
  }

  /// Whether the playbook asks for anything this access provides (else a missing catalogue is no news).
  static func needed(by p: Playbook) -> Bool {
    !p.meta.requires.isEmpty || !(p.meta.setup ?? []).isEmpty || !(p.meta.teardown ?? []).isEmpty
      || (p.meta.assertions ?? [:]).values.contains { $0.tool.map { !AppTools.isOwn($0) } ?? false }
  }
}

/// W3C trace context: one trace per engine process, one span per run and per step.
enum Trace {
  static let traceId: String = hex(16)
  static let runSpan: String = hex(8)
  static var runParent: String { "00-\(traceId)-\(runSpan)-01" }
  static func stepParent() -> String { "00-\(traceId)-\(hex(8))-01" }
  static func hex(_ bytes: Int) -> String {
    var g = SystemRandomNumberGenerator()
    var s = ""
    repeat { s = (0..<bytes).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &g)) }.joined() } while s.allSatisfy { $0 == "0" }
    return s
  }
}

/// Values `{{data.x}}`, `{{captured.x}}`, `{{args.x}}`, `{{value}}` and `<example>` stand for.
struct ToolScope {
  var data: [String: String] = [:]       // front-matter data merged with overrides, references kept as written
  var captured: [String: String] = [:]
  var examples: [String: String] = [:]
  var args: [String: String] = [:]
  var value: String?
  /// Where the stub server of this run listens (`{{stubs.url}}`, `{{stubs.port}}`).
  var stubs: [String: String] = [:]

  private static let braces = try! NSRegularExpression(pattern: #"\{\{\s*([A-Za-z_][A-Za-z0-9_.-]*)\s*\}\}"#)
  private static let angles = try! NSRegularExpression(pattern: #"<([A-Za-z_][A-Za-z0-9_-]*)>"#)

  func lookup(_ name: String) -> String? {
    if name == "value" { return value }
    let parts = name.split(separator: ".", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { return nil }
    switch parts[0] {
    case "data": return data[parts[1]]
    case "captured": return captured[parts[1]]
    case "args": return args[parts[1]]
    case "examples", "example": return examples[parts[1]]
    case "stubs": return stubs[parts[1]]
    default: return nil
    }
  }

  /// Fills what it can; anything unknown stays as written (see `unfilled`).
  func fill(_ text: String) -> String {
    var out = replace(text, Self.braces) { lookup($0) }
    out = replace(out, Self.angles) { examples[$0] ?? data[$0] }
    return out
  }
  func fill(_ m: [String: String]) -> [String: String] { m.mapValues(fill) }

  /// Placeholders left in `text` after filling.
  static func unfilled(_ text: String) -> [String] {
    let ns = text as NSString
    return braces.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
  }

  /// `when: captured.order_id` (or `{{captured.order_id}}`): true when that value is set and not empty.
  func isSet(_ when: String) -> Bool {
    let t = when.trimmingCharacters(in: .whitespaces)
    let name = t.hasPrefix("{{") && t.hasSuffix("}}") ? String(t.dropFirst(2).dropLast(2)).trimmingCharacters(in: .whitespaces) : t
    if let v = lookup(name) { return !v.trimmingCharacters(in: .whitespaces).isEmpty }
    let filled = fill(t)
    return filled != t && !filled.trimmingCharacters(in: .whitespaces).isEmpty
  }

  private func replace(_ text: String, _ re: NSRegularExpression, _ value: (String) -> String?) -> String {
    let ns = text as NSString
    var out = "", last = 0
    for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
      guard let v = value(ns.substring(with: m.range(at: 1))) else { continue }
      out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + v
      last = m.range.location + m.range.length
    }
    return out + ns.substring(from: last)
  }
}

enum ToolJSON {
  /// Arguments as a JSON object. Lists and maps written in YAML arrive as JSON text and are embedded; numbers and
  /// booleans become JSON literals unless the tool's input schema says the field is a string.
  static func arguments(_ args: [String: String], schema: String?) -> String {
    let props = schema.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }?["properties"] as? [String: Any]
    var obj: [String: Any] = [:]
    for (k, v) in args {
      let type = (props?[k] as? [String: Any])?["type"] as? String
      if type == "string" { obj[k] = v; continue }
      let t = v.trimmingCharacters(in: .whitespaces)
      if (t.hasPrefix("{") || t.hasPrefix("[")), let j = try? JSONSerialization.jsonObject(with: Data(t.utf8)) { obj[k] = j; continue }
      if type == nil || type == "integer" || type == "number" || type == "boolean" {
        if t == "true" || t == "false" { obj[k] = t == "true"; continue }
        if let i = Int(t), t.range(of: #"^-?(0|[1-9][0-9]*)$"#, options: .regularExpression) != nil { obj[k] = i; continue }
        if type != nil, let d = Double(t) { obj[k] = d; continue }
      }
      obj[k] = v
    }
    let d = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
    return String(decoding: d, as: UTF8.self)
  }

  static func text(_ o: Any) -> String {
    String(decoding: (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8), as: UTF8.self)
  }

  static func parse(_ text: String?) -> Any? {
    guard let text, let d = text.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
  }

  /// The answer a check reads: MCP results carry it in `structuredContent` or as JSON text in `content`.
  static func roots(_ result: Any) -> [Any] {
    var out = [result]
    if let d = result as? [String: Any] {
      if let s = d["structuredContent"] { out.append(s) }
      if let items = d["content"] as? [[String: Any]] {
        for i in items { if let t = i["text"] as? String, let j = parse(t) { out.append(j) } }
      }
    }
    return out
  }

  /// Compares loosely: `1`, `1.0` and `"1"` are the same value; objects and arrays compare as sorted JSON.
  static func canonical(_ v: Any?) -> String {
    guard let v else { return "<missing>" }
    if v is NSNull { return "null" }
    if let n = v as? NSNumber {
      if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
      let d = n.doubleValue
      return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
    }
    if let s = v as? String {
      if let d = Double(s), s.range(of: #"^-?[0-9]+(\.[0-9]+)?$"#, options: .regularExpression) != nil {
        return d == d.rounded() && abs(d) < 1e15 ? String(Int64(d)) : String(d)
      }
      return s
    }
    let d = (try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])) ?? Data()
    return String(decoding: d, as: UTF8.self)
  }

  static func display(_ v: Any?) -> String {
    guard let v else { return "nothing" }
    if let s = v as? String { return "\"\(s)\"" }
    return canonical(v)
  }

  /// Checks every `path: expected` against a result. `op` (from a predicate) applies to entries that came from `{{value}}`.
  static func mismatches(_ expect: [String: String], in resultJSON: String?, op: String? = nil, opPaths: Set<String> = []) -> [String] {
    guard let result = parse(resultJSON) else { return expect.isEmpty ? [] : ["the tool returned no JSON"] }
    let roots = roots(result)
    var out: [String] = []
    for path in expect.keys.sorted() {
      let wanted = parse(expect[path]!) ?? expect[path]!
      let actual = roots.lazy.compactMap { JSONPathLite.value(at: path, in: $0) }.first
      let o = opPaths.contains(path) ? (op ?? "==") : "=="
      if !compare(actual, o, wanted) {
        out.append("\(path) is \(display(actual)), expected \(o == "==" ? "" : o + " ")\(display(wanted))")
      }
    }
    return out
  }

  static func compare(_ actual: Any?, _ op: String, _ wanted: Any) -> Bool {
    let a = canonical(actual), w = canonical(wanted)
    switch op {
    case "==": return a == w
    case "!=": return a != w
    default:
      guard let x = Double(a), let y = Double(w) else { return false }
      switch op { case ">": return x > y; case "<": return x < y; case ">=": return x >= y; case "<=": return x <= y; default: return false }
    }
  }

  static func capture(_ path: String, from resultJSON: String?) -> String? {
    guard let result = parse(resultJSON) else { return nil }
    guard let v = roots(result).lazy.compactMap({ JSONPathLite.value(at: path, in: $0) }).first else { return nil }
    if let s = v as? String { return s }
    return canonical(v)
  }
}

extension ToolCallRecord {
  var isEnvironmentError: Bool { !ok && (error ?? "").lowercased().hasPrefix("environment:") }
  var isPolicyDenial: Bool { !ok && (policy ?? "").lowercased().hasPrefix("denied") }
  /// One line for a plan, a message or a log.
  var summary: String {
    var s = "\(tool)(\(argumentsJSON))"
    if !ok { s += " → " + (isPolicyDenial ? policy ?? "denied" : error ?? "failed") }
    return s
  }
}

/// Satisfied predicates per device session (device + app + launch arguments). Lives as long as the engine process:
/// the app may forget a login when it is relaunched in another process, so nothing is kept on disk.
final class PrerequisiteSession: @unchecked Sendable {
  static let shared = PrerequisiteSession()
  private let lock = NSLock()
  private var facts: [String: [Predicate]] = [:]

  static func key(device: String, app: String, arguments: [String], environment: [String: String]) -> String {
    ([device, app] + arguments + environment.keys.sorted().map { "\($0)=\(environment[$0]!)" }).joined(separator: "\u{1F}")
  }

  func holds(_ p: Predicate, in key: String) -> Bool {
    lock.withLock { facts[key, default: []].contains { Self.same($0, p) } }
  }

  /// Adds a fact, dropping what it contradicts (same name and arguments, another value).
  func add(_ p: Predicate, in key: String) {
    lock.withLock {
      var list = facts[key, default: []]
      list.removeAll { $0.name == p.name && $0.args == p.args }
      list.append(p)
      facts[key] = list
    }
  }

  /// Forgets everything about the invalidated predicate's family: `cart.has_items` clears every `cart.…` fact.
  func invalidate(_ p: Predicate, in key: String) {
    let family = p.name.split(separator: ".").first.map(String.init) ?? p.name
    lock.withLock { facts[key]?.removeAll { $0.name == p.name || $0.name.hasPrefix(family + ".") || $0.name == family } }
  }

  /// Keeps only what `stays` says. Another test may have signed out or emptied the cart without saying so.
  func keep(in key: String, where stays: (Predicate) -> Bool) { lock.withLock { facts[key]?.removeAll { !stays($0) } } }

  func clear(_ key: String) { lock.withLock { facts[key] = nil } }
  func clearAll() { lock.withLock { facts = [:] } }

  /// A cached fact satisfies a requirement when the names and arguments agree and the value does.
  static func same(_ fact: Predicate, _ wanted: Predicate) -> Bool {
    guard fact.name == wanted.name, wanted.args.allSatisfy({ fact.args[$0.key] == $0.value }) else { return false }
    if wanted.op == nil { return fact.op == nil || fact.value.map { $0 != "0" && $0 != "false" } == true }
    guard let fv = fact.value, let wv = wanted.value, fact.op == "==" || fact.op == nil else { return false }
    return ToolJSON.compare(fv, wanted.op!, wv)
  }
}
