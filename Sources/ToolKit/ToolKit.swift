// ToolKit: the catalogue of tools a playbook may call (scripts, OpenAPI operations, MCP servers).
// The protocols below are the interface the Engine codes against. Change them only additively.
import Foundation
import UnderstudyCore

public enum ToolKitInfo { public static let version = "0.0.1" }

/// The run-time tool catalogue: every tool from `.suite/tools.yaml`, normalised to `ToolSpec`.
public protocol ToolCatalog: Sendable {
  /// All tools the active environment profile and policy allow to be listed (denied tools are not listed).
  func tools() async throws -> [ToolSpec]
  /// Ranked search (BM25 over name + description), boosted by `prefer` patterns such as "shop-api.*".
  func search(_ query: String, prefer: [String], limit: Int) async throws -> [ToolSpec]
  /// Calls a tool. `arguments` is a JSON object as text; values may contain `secret://` references, which are
  /// resolved only inside this call and never appear in the returned record, logs or errors.
  /// Policy is enforced here: a denied call returns a record with `ok == false` and `policy` starting "denied".
  /// Transport failures (connection refused, 5xx) return `ok == false` with `error` starting "environment:",
  /// so the engine can mark the run blocked rather than failed.
  func call(_ tool: String, argumentsJSON: String, purpose: ToolCallPurpose) async -> ToolCallRecord
}

/// Resolves `secret://keychain/<service>/<account>`, `secret://env/<NAME>`, `secret://op/<vault>/<item>/<field>`.
/// Values live only in memory for the duration of one use.
public protocol SecretResolver: Sendable {
  func resolve(_ reference: String) async throws -> String
}

/// The W3C `traceparent` of the step a tool call belongs to. The engine sets it around each call
/// (`ToolTrace.$traceparent.withValue(...)`); a catalogue forwards it (MCP `_meta`, HTTP header) in place of the run-level one.
public enum ToolTrace {
  @TaskLocal public static var traceparent: String?
}
