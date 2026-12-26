// The Model Context Protocol over stdio: one JSON-RPC 2.0 message per line.
// Both eras of the protocol are served (https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning):
//  - modern (2026-07-28): stateless, every request names its version in `_meta`, `server/discover`;
//  - legacy (2025-11-25 and older): an `initialize` handshake first.
// Only tools are offered.
import Foundation

public struct ToolResult: Sendable {
  public var value: JSONValue
  public var isError: Bool
  /// JPEGs, sent after the text.
  public var images: [Data] = []
  public init(_ value: JSONValue, isError: Bool = false, images: [Data] = []) { self.value = value; self.isError = isError; self.images = images }
}

public struct Tool: Sendable {
  /// Steps done, steps in total, what just happened.
  public typealias Progress = @Sendable (Int, Int?, String) -> Void
  public var name: String, title: String, description: String
  public var properties: [String: JSONValue]
  public var required: [String]
  public var readOnly: Bool
  public var destructive: Bool
  public var call: @Sendable (_ arguments: JSONValue, _ progress: @escaping Progress) async throws -> ToolResult

  var definition: JSONValue {
    ["name": .string(name), "title": .string(title), "description": .string(description),
     "inputSchema": ["type": "object", "properties": .object(properties), "required": .array(required.map { .string($0) }), "additionalProperties": false],
     "annotations": ["title": .string(title), "readOnlyHint": .bool(readOnly), "destructiveHint": .bool(destructive)]]
  }

  /// Models often give one string where a list of strings is asked for; the meaning is plain.
  func withLists(_ arguments: JSONValue) -> JSONValue {
    guard case var .object(given) = arguments else { return arguments }
    for (key, value) in given where properties[key]?["type"]?.string == "array" && value.string != nil {
      given[key] = .array(value.string!.isEmpty ? [] : [value])
    }
    return .object(given)
  }

  /// Checks the arguments against the few schema keywords the tools use. Returns what is wrong, for the model to correct.
  func problems(with arguments: JSONValue) -> [String] {
    guard case let .object(given) = arguments else { return ["the arguments must be an object"] }
    var out = required.filter { given[$0] == nil }.map { "`\($0)` is required" }
    for (key, value) in given.sorted(by: { $0.key < $1.key }) {
      guard let schema = properties[key] else {
        out.append("unknown argument `\(key)`; known: \(properties.keys.sorted().joined(separator: ", "))"); continue
      }
      let fits: Bool
      switch schema["type"]?.string {
      case "string": fits = value.string != nil
      case "integer": fits = value.int != nil
      case "boolean": fits = value.bool != nil
      case "array": fits = value.array?.allSatisfy { $0.string != nil } ?? false
      default: fits = true
      }
      if !fits { out.append("`\(key)` must be of type \(schema["type"]?.string ?? "?")"); continue }
      if let allowed = schema["enum"]?.array, !allowed.contains(value) {
        out.append("`\(key)` must be one of: \(allowed.compactMap(\.string).joined(separator: ", "))")
      }
      if let n = value.int, let low = schema["minimum"]?.int, let high = schema["maximum"]?.int, !(low...high).contains(n) {
        out.append("`\(key)` must be between \(low) and \(high)")
      }
    }
    return out
  }
}

public final class MCPServer: @unchecked Sendable {
  public static let modernVersion = "2026-07-28"
  /// Without 2025-03-26, which is the only revision that obliges servers to accept batches.
  public static let legacyVersions = ["2025-11-25", "2025-06-18", "2024-11-05"]

  private enum Meta {
    static let version = "io.modelcontextprotocol/protocolVersion"
    static let capabilities = "io.modelcontextprotocol/clientCapabilities"
    static let server = "io.modelcontextprotocol/serverInfo"
  }
  private struct RPCError: Error { var code: Int, message: String, data: JSONValue? = nil }

  private let info: JSONValue
  private let instructions: String
  private let tools: [Tool]
  private let redact: @Sendable (String) -> String
  private let write: @Sendable (Data) -> Void

  private let lock = NSLock()
  private var initialized = false
  private var inFlight: [JSONValue: Task<Void, Never>] = [:]

  /// `write` gets one complete message, without the line break. It is never called concurrently.
  public init(name: String, title: String, version: String, instructions: String, tools: [Tool],
              redact: @escaping @Sendable (String) -> String = { $0 }, write: @escaping @Sendable (Data) -> Void) {
    info = ["name": .string(name), "title": .string(title), "version": .string(version)]
    self.instructions = instructions; self.tools = tools; self.redact = redact; self.write = write
  }

  /// Answers until the input ends. Then whatever still runs is stopped, and gets `grace` seconds to finish.
  public func serve<S: AsyncSequence>(_ lines: S, grace: TimeInterval = 3) async throws where S.Element == String {
    for try await l in lines { receive(l) }
    lock.withLock { inFlight.values.forEach { $0.cancel() } }
    let deadline = Date().addingTimeInterval(grace)
    while !lock.withLock({ inFlight.isEmpty }), Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
  }

  func receive(_ line: String) {
    guard !line.allSatisfy(\.isWhitespace) else { return }
    guard let message = try? JSONValue.parse(Data(line.utf8)) else { return fail(nil, RPCError(code: -32700, message: "not valid JSON")) }
    var id: JSONValue?
    switch message["id"] {
    case let v? where v.string != nil || v.int != nil: id = v
    case nil: break
    default: return fail(nil, RPCError(code: -32600, message: "the id must be a string or an integer"))
    }
    guard let method = message["method"]?.string, message["jsonrpc"]?.string == "2.0" else {
      if message["result"] != nil || message["error"] != nil { return }     // an answer to something; this server asks nothing
      return fail(id, RPCError(code: -32600, message: "not a JSON-RPC 2.0 request"))
    }
    let params = message["params"] ?? [:]
    guard let id else {
      if method == "notifications/cancelled", let target = params["requestId"] {
        // Taken out of the list first: a cancelled request gets no answer.
        lock.withLock { inFlight.removeValue(forKey: target) }?.cancel()
      }
      return
    }
    do {
      let modern = try era(method, params)
      if method == "tools/call" { try call(id, params, modern: modern) } else { answer(id, try result(method, params, modern: modern), modern: modern) }
    } catch let e as RPCError { fail(id, e) } catch { fail(id, RPCError(code: -32603, message: "\(error)")) }
  }

  // MARK: Requests

  /// Whether the request follows the modern protocol; throws when it follows neither.
  private func era(_ method: String, _ params: JSONValue) throws -> Bool {
    let meta = params["_meta"]
    if let asked = meta?[Meta.version] {
      guard asked.string == Self.modernVersion else {
        throw RPCError(code: -32022, message: "Unsupported protocol version", data: ["supported": [.string(Self.modernVersion)], "requested": asked])
      }
      guard case .object = meta?[Meta.capabilities] else { throw RPCError(code: -32602, message: "_meta lacks \(Meta.capabilities)") }
      return true
    }
    if method == "initialize" || method == "ping" || lock.withLock({ initialized }) { return false }
    throw RPCError(code: -32602, message: "_meta lacks \(Meta.version) (\(Self.modernVersion)); clients of older versions start with `initialize`")
  }

  private func result(_ method: String, _ params: JSONValue, modern: Bool) throws -> [String: JSONValue] {
    let capabilities: JSONValue = ["tools": [:]]
    switch method {
    case "server/discover" where modern:
      return ["supportedVersions": [.string(Self.modernVersion)], "capabilities": capabilities, "instructions": .string(instructions),
              "ttlMs": 3_600_000, "cacheScope": "private"]
    case "initialize" where !modern:
      lock.withLock { initialized = true }
      let asked = params["protocolVersion"]?.string ?? ""
      return ["protocolVersion": .string(Self.legacyVersions.contains(asked) ? asked : Self.legacyVersions[0]),
              "capabilities": capabilities, "serverInfo": info, "instructions": .string(instructions)]
    case "ping" where !modern: return [:]
    case "tools/list":
      var r: [String: JSONValue] = ["tools": .array(tools.map(\.definition))]
      if modern { r["ttlMs"] = 3_600_000; r["cacheScope"] = "private" }
      return r
    default: throw RPCError(code: -32601, message: "unknown method \(method)")
    }
  }

  private func call(_ id: JSONValue, _ params: JSONValue, modern: Bool) throws {
    guard let name = params["name"]?.string, let tool = tools.first(where: { $0.name == name }) else {
      throw RPCError(code: -32602, message: "unknown tool \(params["name"]?.text ?? "(no name)")")
    }
    let arguments = params["arguments"] ?? [:]
    let token = params["_meta"]?["progressToken"]
    // The lock makes sure the task is listed before it can look for itself.
    try lock.withLock {
      guard inFlight[id] == nil else { throw RPCError(code: -32600, message: "a request with this id is still running") }
      inFlight[id] = Task { [self] in
        let r = await run(tool, arguments) { [self] done, total, message in
          guard let token else { return }
          var p: [String: JSONValue] = ["progressToken": token, "progress": .int(done), "message": .string(message)]
          if let total { p["total"] = .int(total) }
          lock.withLock { if inFlight[id] != nil { send(["method": "notifications/progress", "params": .object(p)]) } }
        }
        // The text repeats the structured value for clients that only read text.
        let structured = r.value.string == nil
        let images: [JSONValue] = r.images.map { ["type": "image", "data": .string($0.base64EncodedString()), "mimeType": "image/jpeg"] }
        var out: [String: JSONValue] = ["content": .array([["type": "text", "text": .string(r.value.string ?? r.value.text)]] + images), "isError": .bool(r.isError)]
        if structured { out["structuredContent"] = r.value }
        guard lock.withLock({ inFlight.removeValue(forKey: id) }) != nil else { return }
        answer(id, out, modern: modern)
      }
    }
  }

  private func run(_ tool: Tool, _ arguments: JSONValue, _ progress: @escaping Tool.Progress) async -> ToolResult {
    let arguments = tool.withLists(arguments), problems = tool.problems(with: arguments)
    guard problems.isEmpty else { return ToolResult(.string(problems.joined(separator: "\n")), isError: true) }
    do { return try await tool.call(arguments, progress) } catch { return ToolResult(.string("\(error)"), isError: true) }
  }

  // MARK: Answers

  private func answer(_ id: JSONValue, _ result: [String: JSONValue], modern: Bool) {
    var r = result
    if modern { r["resultType"] = "complete"; r["_meta"] = [Meta.server: info] }
    lock.withLock { send(["id": id, "result": .object(r)]) }
  }

  private func fail(_ id: JSONValue?, _ e: RPCError) {
    var error: [String: JSONValue] = ["code": .int(e.code), "message": .string(e.message)]
    error["data"] = e.data
    var m: [String: JSONValue] = ["error": .object(error)]
    m["id"] = id                                        // left out when unknown: MCP allows no null id
    lock.withLock { send(m) }
  }

  /// Only with the lock held, so that messages never mix.
  private func send(_ message: [String: JSONValue]) {
    var m = message
    for key in ["result", "params", "error"] { m[key] = m[key]?.mapStrings(redact) }
    m["jsonrpc"] = "2.0"
    write(JSONValue.object(m).line)
  }
}
