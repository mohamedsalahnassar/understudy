// .suite/tools.yaml loader: environments, sources, policy. Errors carry file:line.
import Foundation
import UnderstudyCore
import Yams

struct ScriptConfig { var name: String; var run: String; var inputs: [(String, String)]; var outputs: [(String, String)]
  var mutating: Bool; var destructive: Bool; var description: String?; var timeout: TimeInterval; var line: Int }
struct OpenAPIConfig { var name: String; var spec: String; var allow: [String]?; var bearer: String?; var headers: [String: String]
  var baseURL: String?; var timeout: TimeInterval; var line: Int }
struct MCPConfig { var name: String; var command: String?; var args: [String]; var env: [String: String]; var tools: [String]?
  var url: String?; var transport: String?; var timeout: TimeInterval; var cwd: String?; var line: Int }
struct SkillConfig { var name: String; var path: String; var line: Int }

enum SourceConfig {
  case script(ScriptConfig), openapi(OpenAPIConfig), mcp(MCPConfig), skill(SkillConfig)
  var name: String {
    switch self { case .script(let c): return c.name; case .openapi(let c): return c.name; case .mcp(let c): return c.name; case .skill(let c): return c.name }
  }
}

public struct ToolPolicyConfig: Sendable {
  public var readOnlyByDefault = true
  public var mutatingRequires: [String] = []
  public var deny: [String] = []
  /// UI-action deny patterns (labels, identifiers) the engine's action guard enforces. Not used for tool calls.
  public var denyActions: [String] = []
  public var confirm: [String] = []
  public var ciPreapproved: [String] = []
  public init() {}
}

struct ToolsConfig {
  var file: URL
  var root: URL                                   // folder that holds `.suite/`; relative paths resolve here
  var environments: [(name: String, values: [String: String])]
  var sources: [SourceConfig]
  var policy: ToolPolicyConfig

  static let topKeys: Set<String> = ["environments", "sources", "policy"]
  static let policyKeys: Set<String> = ["read_only_by_default", "mutating_requires", "deny", "deny_actions", "confirm", "ci_preapproved", "audit"]

  /// Walks up from `start` to the first `.suite/tools.yaml`.
  static func find(from start: URL) -> URL? {
    var isDir: ObjCBool = false
    var dir = start
    if FileManager.default.fileExists(atPath: start.path, isDirectory: &isDir), !isDir.boolValue { dir = start.deletingLastPathComponent() }
    dir = dir.standardizedFileURL
    while true {
      let candidate = dir.appendingPathComponent(".suite/tools.yaml")
      if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
      let parent = (dir.path as NSString).deletingLastPathComponent
      if parent == dir.path || parent.isEmpty { return nil }
      dir = URL(fileURLWithPath: parent, isDirectory: true)
    }
  }

  static func load(_ file: URL) throws -> ToolsConfig {
    let text: String
    do { text = try String(contentsOf: file, encoding: .utf8) } catch { throw UnderstudyError("tools", "cannot read \(file.path): \(error.localizedDescription)") }
    let root: Node
    do {
      guard let n = try Yams.compose(yaml: text) else { throw UnderstudyError("tools", "\(file.path): the file is empty") }
      root = n
    } catch let e as UnderstudyError { throw e } catch { throw UnderstudyError("tools", "\(file.path): invalid YAML: \(error)") }
    let p = Parser(file: file.path)
    let top = try p.mapping(root, "the top level", allowed: topKeys)
    var cfg = ToolsConfig(file: file, root: file.deletingLastPathComponent().deletingLastPathComponent(),
                          environments: [], sources: [], policy: ToolPolicyConfig())
    if let envs = top["environments"] {
      let m = try p.mapping(envs, "environments", allowed: nil)
      for (name, node) in p.ordered(envs) {
        _ = m
        let vals = try p.mapping(node, "environment \"\(name)\"", allowed: nil)
        cfg.environments.append((name, vals.mapValues { String(describing: $0.any) }))
      }
    }
    if let srcs = top["sources"] {
      guard let seq = srcs.sequence else { throw p.error(srcs, "sources must be a list") }
      var names = Set<String>()
      for item in seq {
        let s = try p.source(item, root: cfg.root)
        if !names.insert(s.name).inserted { throw p.error(item, "duplicate source name \"\(s.name)\"") }
        cfg.sources.append(s)
      }
    }
    if let pol = top["policy"] {
      let m = try p.mapping(pol, "policy", allowed: policyKeys)
      if let v = m["read_only_by_default"] { guard let b = v.bool else { throw p.error(v, "read_only_by_default must be true or false") }; cfg.policy.readOnlyByDefault = b }
      // `[env in (staging, uat)]` is a YAML flow list that splits inside the parentheses: put it back together.
      cfg.policy.mutatingRequires = Self.splitConditions(try p.strings(m["mutating_requires"], "mutating_requires"))
      cfg.policy.deny = try p.strings(m["deny"], "deny")
      cfg.policy.denyActions = try p.strings(m["deny_actions"], "deny_actions")
      cfg.policy.confirm = try p.strings(m["confirm"], "confirm")
      cfg.policy.ciPreapproved = try p.strings(m["ci_preapproved"], "ci_preapproved")
      for r in cfg.policy.mutatingRequires where PolicyEngine.parseCondition(r) == nil {
        throw p.error(m["mutating_requires"]!, "cannot read the condition \"\(r)\" (use `env in (a, b)`, `env == a` or `env != a`)")
      }
    }
    return cfg
  }

  static func splitConditions(_ items: [String]) -> [String] {
    var out: [String] = []; var cur = ""; var depth = 0
    for ch in items.joined(separator: ", ") {
      if ch == "(" { depth += 1 } else if ch == ")" { depth = max(0, depth - 1) }
      if ch == ",", depth == 0 { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = "" } else { cur.append(ch) }
    }
    out.append(cur.trimmingCharacters(in: .whitespaces))
    return out.filter { !$0.isEmpty }
  }

  /// Fills `{{env.x}}` from the profile in every string of a decoded value.
  static func substitute(_ s: String, env: [String: String], envName: String?, context: String) throws -> String {
    guard s.contains("{{") else { return s }
    var out = s
    let re = try! NSRegularExpression(pattern: #"\{\{\s*env\.([A-Za-z0-9_-]+)\s*\}\}"#)
    let ns = out as NSString
    for m in re.matches(in: out, range: NSRange(location: 0, length: ns.length)).reversed() {
      let key = ns.substring(with: m.range(at: 1))
      guard let v = env[key] else {
        throw UnderstudyError("tools", "\(context): {{env.\(key)}} is not defined in environment \"\(envName ?? "(none)")\"")
      }
      out = (out as NSString).replacingCharacters(in: m.range, with: v)
    }
    return out
  }
}

private struct Parser {
  let file: String
  func line(_ n: Node) -> Int { n.mark?.line ?? 0 }
  func error(_ n: Node, _ msg: String) -> UnderstudyError { UnderstudyError("tools", "\(file):\(line(n)): \(msg)") }

  func ordered(_ n: Node) -> [(String, Node)] {
    guard let m = n.mapping else { return [] }
    return m.compactMap { k, v in k.string.map { ($0, v) } }
  }
  func mapping(_ n: Node, _ what: String, allowed: Set<String>?) throws -> [String: Node] {
    guard n.mapping != nil else { throw error(n, "\(what) must be a mapping") }
    var out: [String: Node] = [:]
    for (k, v) in n.mapping! {
      guard let key = k.string else { throw error(k, "keys in \(what) must be text") }
      if let allowed, !allowed.contains(key) { throw error(k, "unknown key \"\(key)\" in \(what) (known: \(allowed.sorted().joined(separator: ", ")))") }
      out[key] = v
    }
    return out
  }
  func strings(_ n: Node?, _ what: String) throws -> [String] {
    guard let n else { return [] }
    if let s = n.scalar { return [s.string] }
    guard let seq = n.sequence else { throw error(n, "\(what) must be a list of text values") }
    return try seq.map { guard let s = $0.scalar?.string else { throw error($0, "\(what) must be a list of text values") }; return s }
  }
  func stringMap(_ n: Node?, _ what: String) throws -> [String: String] {
    guard let n else { return [:] }
    return try mapping(n, what, allowed: nil).mapValues { String(describing: $0.any) }
  }
  func pairs(_ n: Node?, _ what: String) throws -> [(String, String)] {
    guard let n else { return [] }
    _ = try mapping(n, what, allowed: nil)
    return ordered(n).map { ($0.0, String(describing: $0.1.any)) }
  }
  func seconds(_ n: Node?, _ default: TimeInterval) throws -> TimeInterval {
    guard let n else { return `default` }
    guard let d = n.float ?? n.int.map(Double.init), d > 0 else { throw error(n, "timeout must be a number of seconds") }
    return d
  }

  static let kinds = ["script", "openapi", "mcp", "skill"]
  static let allowedKeys: [String: Set<String>] = [
    "script": ["name", "run", "inputs", "outputs", "mutating", "destructive", "description", "timeout"],
    "openapi": ["spec", "name", "allow", "auth", "base_url", "headers", "timeout"],
    "mcp": ["name", "command", "args", "env", "tools", "url", "transport", "oauth", "timeout", "cwd"],
    "skill": ["path", "name"],
  ]
  static let primary = ["script": "run", "openapi": "spec", "mcp": "command", "skill": "path"]

  func source(_ item: Node, root: URL) throws -> SourceConfig {
    guard item.mapping != nil else { throw error(item, "each source must be a mapping such as `openapi: specs/api.yaml` or `mcp: {name: …}`") }
    var kind: String?
    var fields: [String: Node] = [:]
    for (k, v) in item.mapping! {
      guard let key = k.string else { throw error(k, "keys in a source must be text") }
      if Self.kinds.contains(key) {
        if let kind { throw error(k, "a source has one kind, found both \"\(kind)\" and \"\(key)\"") }
        kind = key
        if v.mapping != nil {
          for (k2, v2) in v.mapping! {
            guard let key2 = k2.string else { throw error(k2, "keys in \(key) must be text") }
            fields[key2] = v2
          }
        } else { fields[Self.primary[key]!] = v }
      } else { fields[key] = v }
    }
    guard let kind else { throw error(item, "a source needs one of: \(Self.kinds.joined(separator: ", "))") }
    let allowedSet = Self.allowedKeys[kind]!
    for (key, node) in fields where !allowedSet.contains(key) {
      throw error(node, "unknown key \"\(key)\" in \(kind) source (known: \(allowedSet.sorted().joined(separator: ", ")))")
    }
    func str(_ k: String) throws -> String? {
      guard let n = fields[k] else { return nil }
      guard let s = n.scalar?.string else { throw error(n, "\(k) must be text") }
      return s
    }
    func bool(_ k: String, _ d: Bool) throws -> Bool {
      guard let n = fields[k] else { return d }
      guard let b = n.bool else { throw error(n, "\(k) must be true or false") }
      return b
    }
    let ln = line(item)
    switch kind {
    case "script":
      guard let name = try str("name") else { throw error(item, "a script source needs a name") }
      guard let run = try str("run") else { throw error(item, "script \"\(name)\" needs run:") }
      return .script(ScriptConfig(name: name, run: run, inputs: try pairs(fields["inputs"], "inputs"), outputs: try pairs(fields["outputs"], "outputs"),
                                  mutating: try bool("mutating", true), destructive: try bool("destructive", false), description: try str("description"),
                                  timeout: try seconds(fields["timeout"], 60), line: ln))
    case "openapi":
      guard let spec = try str("spec") else { throw error(item, "an openapi source needs a spec file") }
      var bearer: String?
      if let a = fields["auth"] {
        let m = try mapping(a, "auth", allowed: ["bearer"])
        if let b = m["bearer"] { guard let s = b.scalar?.string else { throw error(b, "bearer must be a secret:// reference") }; bearer = s }
      }
      let defaultName = URL(fileURLWithPath: spec).deletingPathExtension().lastPathComponent
      return .openapi(OpenAPIConfig(name: try str("name") ?? defaultName, spec: spec, allow: fields["allow"] == nil ? nil : try strings(fields["allow"], "allow"),
                                    bearer: bearer, headers: try stringMap(fields["headers"], "headers"), baseURL: try str("base_url"),
                                    timeout: try seconds(fields["timeout"], 30), line: ln))
    case "mcp":
      guard let name = try str("name") else { throw error(item, "an mcp source needs a name") }
      let command = try str("command"), url = try str("url")
      guard command != nil || url != nil else { throw error(item, "mcp source \"\(name)\" needs command: (stdio) or url:") }
      return .mcp(MCPConfig(name: name, command: command, args: try strings(fields["args"], "args"), env: try stringMap(fields["env"], "env"),
                            tools: fields["tools"] == nil ? nil : try strings(fields["tools"], "tools"), url: url, transport: try str("transport"),
                            timeout: try seconds(fields["timeout"], 30), cwd: try str("cwd"), line: ln))
    default:
      guard let path = try str("path") else { throw error(item, "a skill source needs a path") }
      return .skill(SkillConfig(name: try str("name") ?? URL(fileURLWithPath: path).lastPathComponent, path: path, line: ln))
    }
  }
}

extension ToolsConfig {
  func path(_ p: String) -> URL {
    if p.hasPrefix("/") { return URL(fileURLWithPath: p) }
    let a = root.appendingPathComponent(p)
    if FileManager.default.fileExists(atPath: a.path) { return a }
    let b = file.deletingLastPathComponent().appendingPathComponent(p)
    return FileManager.default.fileExists(atPath: b.path) ? b : a
  }
}
