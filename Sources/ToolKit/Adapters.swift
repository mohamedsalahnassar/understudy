// Source adapters. Each one normalises its tools to `ToolSpec` and performs calls with already-resolved arguments.
import Foundation
import GovernanceKit
import UnderstudyCore
import Yams

struct AdapterContext: Sendable {
  var traceparent: String?
  /// Resolves one `secret://` reference and registers the value with the redactor.
  var secret: @Sendable (String) async throws -> String
}

struct AdapterOutput {
  var ok: Bool
  var result: Any?
  var error: String?
  static func fail(_ e: String, result: Any? = nil) -> AdapterOutput { AdapterOutput(ok: false, result: result, error: e) }
}

protocol ToolAdapter: Sendable {
  var source: String { get }
  func specs() async throws -> [ToolSpec]
  /// `tool` is the bare name (after "<source>.").
  func call(tool: String, arguments: [String: Any], context: AdapterContext) async -> AdapterOutput
  func shutdown() async
}
extension ToolAdapter { func shutdown() async {} }

func normalizeYAML(_ any: Any?) -> Any {
  switch any {
  case let d as [AnyHashable: Any]: return Dictionary(uniqueKeysWithValues: d.map { (String(describing: $0.key), normalizeYAML($0.value)) })
  case let a as [Any]: return a.map { normalizeYAML($0) }
  case let date as Date: return ISO8601DateFormatter().string(from: date)
  case .none: return NSNull()
  default: return any!
  }
}

func jsonSchemaType(_ t: String) -> (type: String, required: Bool) {
  var s = t.trimmingCharacters(in: .whitespaces); var req = true
  if s.hasSuffix("?") { s.removeLast(); req = false }
  switch s.lowercased() {
  case "int", "integer": return ("integer", req)
  case "float", "double", "number": return ("number", req)
  case "bool", "boolean": return ("boolean", req)
  case "object", "dict", "map": return ("object", req)
  case "array", "list": return ("array", req)
  default: return ("string", req)
  }
}

func schemaFromPairs(_ pairs: [(String, String)]) -> String? {
  guard !pairs.isEmpty else { return nil }
  var props: [String: Any] = [:]; var required: [String] = []
  for (k, v) in pairs { let t = jsonSchemaType(v); props[k] = ["type": t.type]; if t.required { required.append(k) } }
  var schema: [String: Any] = ["type": "object", "properties": props]
  if !required.isEmpty { schema["required"] = required.sorted() }
  return JSON.string(schema)
}

// MARK: - script

struct ScriptAdapter: ToolAdapter {
  var config: ScriptConfig
  var root: URL
  var source: String { config.name }
  var toolName: String { "run" }

  func specs() async throws -> [ToolSpec] {
    let desc = config.description ?? "Script \(config.run)"
    return [ToolSpec(name: "\(config.name).\(toolName)", source: config.name, kind: .script, description: desc,
                     inputSchemaJSON: schemaFromPairs(config.inputs), outputSchemaJSON: schemaFromPairs(config.outputs),
                     readOnly: !config.mutating, destructive: config.destructive)]
  }

  func call(tool: String, arguments: [String: Any], context: AdapterContext) async -> AdapterOutput {
    for (k, v) in config.inputs where jsonSchemaType(v).required && arguments[k] == nil {
      return .fail("invalid arguments: missing required input \"\(k)\"")
    }
    var command = config.run
    let first = command.split(separator: " ").first.map(String.init) ?? ""
    let firstPath = first.hasPrefix("/") ? first : root.appendingPathComponent(first).path
    if first.hasSuffix(".py"), FileManager.default.fileExists(atPath: firstPath), !FileManager.default.isExecutableFile(atPath: firstPath) { command = "python3 " + command }
    let stdin = Data(JSON.string(arguments).utf8)
    // Org policy lock: a script is a child process that could reach the network by itself.
    if let why = Egress.refusal(.process, command, component: "ToolKit.ScriptAdapter") { return .fail("denied: \(why)") }
    let r = await ProcessRunner.run("/bin/sh", ["-c", "exec " + command], stdin: stdin, cwd: root, timeout: config.timeout)
    if let e = r.launchError { return .fail("environment: cannot start script: \(e)") }
    if r.timedOut { return .fail("timeout: script \(config.name) did not finish within \(Int(config.timeout)) s", result: nil) }
    if r.status != 0 {
      let tail = String(r.stderr.suffix(600)).trimmingCharacters(in: .whitespacesAndNewlines)
      return .fail("script exited with status \(r.status)" + (tail.isEmpty ? "" : ": \(tail)"))
    }
    let out = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let obj = JSON.parse(out) as? [String: Any] else { return .fail("script output is not a single JSON object") }
    return AdapterOutput(ok: true, result: obj, error: nil)
  }
}

// MARK: - skill (listed only)

struct SkillAdapter: ToolAdapter {
  var config: SkillConfig
  var root: URL
  var source: String { config.name }

  func specs() async throws -> [ToolSpec] {
    let dir = config.path.hasPrefix("/") ? URL(fileURLWithPath: config.path) : root.appendingPathComponent(config.path)
    let file = dir.appendingPathComponent("SKILL.md")
    guard let text = try? String(contentsOf: file, encoding: .utf8) else {
      throw UnderstudyError("tools", "skill \(config.name): cannot read \(file.path)")
    }
    var name = config.name, desc = ""
    if text.hasPrefix("---"), let end = text.range(of: "\n---", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex) {
      let fm = String(text[text.index(text.startIndex, offsetBy: 3)..<end.lowerBound])
      if let m = try? Yams.load(yaml: fm) as? [String: Any] {
        name = (m["name"] as? String) ?? name; desc = (m["description"] as? String) ?? ""
      }
    }
    return [ToolSpec(name: "\(config.name).\(name)", source: config.name, kind: .skill,
                     description: desc + " (skill: listed only, not callable in this release)", readOnly: true)]
  }

  func call(tool: String, arguments: [String: Any], context: AdapterContext) async -> AdapterOutput {
    .fail("skills are listed only and are not callable yet")
  }
}
