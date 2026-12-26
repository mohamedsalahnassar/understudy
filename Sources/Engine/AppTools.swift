// Tools the engine has itself, for typed checks, without a tool catalogue: what the app stored, and what it asked of the stub server.
// A check names them like any other tool: `assertions: { saved: { tool: app.database, args: {…}, expect: {…} } }`.
import DeviceKit
import Foundation
import UnderstudyCore

public enum AppTools {
  /// name: arguments (required first), purpose.
  public static let all: [(name: String, required: [String], optional: [String], does: String)] = [
    ("app.database", ["file", "query"], [], "rows of a SELECT on the app's SQLite file"),
    ("app.file", ["path"], [], "a file the app wrote: whether it exists, its text or JSON"),
    ("app.preference", ["key"], ["file"], "a value from UserDefaults or SharedPreferences"),
    ("app.requests", ["on"], [], "how often the app called the stub server"),
  ]
  static func isOwn(_ tool: String) -> Bool { all.contains { $0.name == tool } }

  /// A mistake in the playbook; nil when the call is well formed.
  public static func problem(_ tool: String, args: [String: String], hasStubs: Bool) -> String? {
    guard tool.hasPrefix("app.") else { return nil }
    guard let t = all.first(where: { $0.name == tool }) else { return "there is no tool `\(tool)` (built in: \(all.map(\.name).joined(separator: ", ")))" }
    if let k = t.required.first(where: { (args[$0] ?? "").isEmpty }) { return "`\(tool)` needs `\(k)`" }
    if let k = args.keys.sorted().first(where: { !(t.required + t.optional).contains($0) }) { return "`\(tool)` has no argument `\(k)`" }
    if tool == "app.requests", !hasStubs { return "`app.requests` needs `stubs:` in the front-matter" }
    return nil
  }

  /// Checks and only checks: these read, so they have no place in setup or teardown.
  static func call(_ tool: String, _ args: [String: String], app: String, device: DeviceInfo, stubs: StubServer?) async throws -> [String: Any] {
    switch tool {
    case "app.requests":
      let parts = args["on"]!.split(separator: " ", maxSplits: 1).map(String.init)
      guard parts.count == 2 else { throw UnderstudyError("app-data", "`on` must be a method and a path, such as \"POST /orders\"") }
      guard let stubs else { throw UnderstudyError("app-data", "this playbook has no stubs") }
      return ["count": stubs.count(parts[0], parts[1])]
    case "app.database":
      guard let rows = try await AppData.rows(args["query"]!, in: args["file"]!, of: app, on: device) else { return ["exists": false, "count": 0, "rows": []] }
      return ["exists": true, "count": rows.count, "rows": rows]
    case "app.file":
      guard let d = try await AppData.file(args["path"]!, of: app, on: device) else { return ["exists": false] }
      var out: [String: Any] = ["exists": true, "bytes": d.count]
      if let j = try? JSONSerialization.jsonObject(with: d) { out["json"] = j }
      if let t = String(data: d, encoding: .utf8) { out["text"] = t.trimmingCharacters(in: .newlines) }
      return out
    default:
      let v = try await AppData.preference(args["key"]!, file: args["file"], of: app, on: device)
      guard let v, JSONSerialization.isValidJSONObject([v]) else { return v == nil ? ["set": false] : ["set": true, "value": "\(v!)"] }
      return ["set": true, "value": v]
    }
  }
}
