// MCP adapter (stdio). Speaks JSON-RPC 2.0, one message per line.
// Handshake: first `server/discover` (MCP 2026-07-28, stateless: every request carries its protocol version and
// capabilities in `_meta`); if the server answers with an error or not at all, fall back to the older
// `initialize` + `notifications/initialized`. Streamable HTTP is not implemented in this release.
import Foundation
import GovernanceKit
import UnderstudyCore

let mcpStatelessVersion = "2026-07-28"
let mcpLegacyVersion = "2025-06-18"

final class MCPClient: @unchecked Sendable {
  private let process = Process()
  private let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
  private let lock = NSLock()
  private var buffer = Data()
  private var stderrTail = Data()
  private var pending: [Int: CheckedContinuation<[String: Any], Never>] = [:]
  private var nextID = 1
  private var closed = false
  private(set) var stateless = false
  private(set) var protocolVersion = mcpLegacyVersion

  init(command: String, args: [String], env: [String: String], cwd: URL?) throws {
    if command.contains("/") { process.executableURL = URL(fileURLWithPath: command.hasPrefix("/") ? command : (cwd?.appendingPathComponent(command).path ?? command)) }
    else { process.executableURL = URL(fileURLWithPath: "/usr/bin/env"); process.arguments = [command] + args }
    if command.contains("/") { process.arguments = args }
    process.environment = ProcessInfo.processInfo.environment.merging(env) { $1 }
    process.currentDirectoryURL = cwd
    process.standardInput = inPipe; process.standardOutput = outPipe; process.standardError = errPipe
    outPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
      let d = h.availableData
      if d.isEmpty { h.readabilityHandler = nil; self?.finish() } else { self?.receive(d) }
    }
    errPipe.fileHandleForReading.readabilityHandler = { [weak self] h in
      let d = h.availableData
      if d.isEmpty { h.readabilityHandler = nil; return }
      self?.lock.lock(); self?.stderrTail.append(d); if let n = self?.stderrTail.count, n > 8000 { self?.stderrTail.removeFirst(n - 8000) }; self?.lock.unlock()
    }
    try process.run()
  }

  var stderrText: String { lock.lock(); defer { lock.unlock() }; return String(decoding: stderrTail, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }

  private func receive(_ d: Data) {
    lock.lock(); buffer.append(d)
    var lines: [Data] = []
    while let nl = buffer.firstIndex(of: 10) { lines.append(buffer[buffer.startIndex..<nl]); buffer.removeSubrange(buffer.startIndex...nl) }
    lock.unlock()
    for l in lines {
      guard let msg = (try? JSONSerialization.jsonObject(with: l)) as? [String: Any] else { continue }
      if let id = msg["id"] as? Int, msg["method"] == nil {
        lock.lock(); let c = pending.removeValue(forKey: id); lock.unlock()
        c?.resume(returning: msg)
      } else if let method = msg["method"] as? String, let id = msg["id"] {
        // A server-initiated request (roots, sampling, ping): this client supports none of them.
        _ = method
        write(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "not supported by this client"]])
      }
    }
  }

  private func finish() {
    lock.lock(); closed = true; let all = pending; pending = [:]; lock.unlock()
    for (_, c) in all { c.resume(returning: ["error": ["code": -32000, "message": "server closed the connection"]]) }
  }

  private func write(_ obj: [String: Any]) {
    guard var d = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]) else { return }
    d.append(10)
    try? inPipe.fileHandleForWriting.write(contentsOf: d)
  }

  private func allocateID() -> Int { lock.lock(); defer { lock.unlock() }; let id = nextID; nextID += 1; return id }

  /// Sends a request and waits for the matching response (or `timeout`).
  func request(_ method: String, _ params: [String: Any], timeout: TimeInterval) async -> [String: Any] {
    let id = allocateID()
    var p = params
    if stateless {
      var meta = (p["_meta"] as? [String: Any]) ?? [:]
      meta["io.modelcontextprotocol/protocolVersion"] = protocolVersion
      meta["io.modelcontextprotocol/clientCapabilities"] = [String: Any]()
      meta["io.modelcontextprotocol/clientInfo"] = ["name": "understudy", "version": ToolKitInfo.version]
      p["_meta"] = meta
    }
    return await withCheckedContinuation { (cont: CheckedContinuation<[String: Any], Never>) in
      lock.lock()
      if closed { lock.unlock(); cont.resume(returning: ["error": ["code": -32000, "message": "server closed the connection"]]); return }
      pending[id] = cont; lock.unlock()
      write(["jsonrpc": "2.0", "id": id, "method": method, "params": p])
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
        guard let self else { return }
        self.lock.lock(); let c = self.pending.removeValue(forKey: id); self.lock.unlock()
        c?.resume(returning: ["error": ["code": -32001, "message": "timeout: no answer to \(method) within \(Int(timeout)) s"]])
      }
    }
  }

  /// `server/discover` first; the old `initialize` handshake if that is refused or unanswered.
  func handshake(timeout: TimeInterval) async throws {
    stateless = true; protocolVersion = mcpStatelessVersion
    let d = await request("server/discover", [:], timeout: min(timeout, 5))
    if let r = d["result"] as? [String: Any] {
      if let versions = r["supportedVersions"] as? [String], !versions.contains(mcpStatelessVersion), let v = versions.sorted().last { protocolVersion = v }
      return
    }
    stateless = false; protocolVersion = mcpLegacyVersion
    let i = await request("initialize", ["protocolVersion": mcpLegacyVersion, "capabilities": [String: Any](),
                                         "clientInfo": ["name": "understudy", "version": ToolKitInfo.version]], timeout: timeout)
    guard let r = i["result"] as? [String: Any] else {
      let msg = ((i["error"] as? [String: Any])?["message"] as? String) ?? "no answer"
      let tail = stderrText
      throw UnderstudyError("tools", "mcp handshake failed: \(msg)" + (tail.isEmpty ? "" : " (stderr: \(String(tail.suffix(300))))"))
    }
    if let v = r["protocolVersion"] as? String { protocolVersion = v }
    write(["jsonrpc": "2.0", "method": "notifications/initialized"])
  }

  func stop() {
    outPipe.fileHandleForReading.readabilityHandler = nil; errPipe.fileHandleForReading.readabilityHandler = nil
    try? inPipe.fileHandleForWriting.close()
    if process.isRunning { process.terminate() }
    finish()
  }
}

actor MCPSession {
  private var client: MCPClient?
  private(set) var usedStateless: Bool?
  func get(_ make: () throws -> MCPClient, handshake timeout: TimeInterval) async throws -> MCPClient {
    if let client { return client }
    let c = try make()
    do { try await c.handshake(timeout: timeout) } catch { c.stop(); throw error }
    client = c; usedStateless = c.stateless
    return c
  }
  func stop() { client?.stop(); client = nil }
}

struct MCPAdapter: ToolAdapter {
  var config: MCPConfig
  var root: URL
  var secret: @Sendable (String) async throws -> String
  private let session = MCPSession()
  var source: String { config.name }

  init(config: MCPConfig, root: URL, secret: @escaping @Sendable (String) async throws -> String) {
    self.config = config; self.root = root; self.secret = secret
  }

  /// Which handshake the server accepted: true = `server/discover`, false = `initialize`, nil = not connected yet.
  func negotiatedStateless() async -> Bool? { await session.usedStateless }

  private func connect() async throws -> MCPClient {
    guard let command = config.command else {
      throw UnderstudyError("tools", "mcp \(config.name): only stdio servers (command:) are supported in this release; url: (Streamable HTTP) is not implemented")
    }
    var env: [String: String] = [:]
    for (k, v) in config.env { env[k] = v.contains("secret://") ? try await secret(v) : v }
    let cwd = config.cwd.map { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : root.appendingPathComponent($0) } ?? root
    let args = config.args
    return try await session.get({
      // Org policy lock: an MCP server is a child process that could reach the network by itself.
      if let why = Egress.refusal(.mcp, command, component: "ToolKit.MCPAdapter") { throw UnderstudyError("tools", "denied: \(why)") }
      do { return try MCPClient(command: command, args: args, env: env, cwd: cwd) }
      catch { throw UnderstudyError("tools", "environment: cannot start mcp server \(command): \(error.localizedDescription)") }
    }, handshake: config.timeout)
  }

  func specs() async throws -> [ToolSpec] {
    let c = try await connect()
    var tools: [[String: Any]] = []; var cursor: String?
    for _ in 0..<20 {
      let r = await c.request("tools/list", cursor.map { ["cursor": $0] } ?? [:], timeout: config.timeout)
      guard let res = r["result"] as? [String: Any] else {
        throw UnderstudyError("tools", "mcp \(config.name): tools/list failed: \(((r["error"] as? [String: Any])?["message"] as? String) ?? "no answer")")
      }
      tools += (res["tools"] as? [[String: Any]]) ?? []
      cursor = res["nextCursor"] as? String
      if cursor == nil { break }
    }
    var out: [ToolSpec] = []
    for t in tools {
      guard let name = t["name"] as? String else { continue }
      if let allow = config.tools, !allow.contains(where: { globMatch($0, name) }) { continue }
      let ann = t["annotations"] as? [String: Any] ?? [:]
      // Unknown = mutating (the MCP default for readOnlyHint is false).
      let readOnly = (ann["readOnlyHint"] as? Bool) ?? false
      let destructive = readOnly ? false : ((ann["destructiveHint"] as? Bool) ?? false)
      var desc = (t["description"] as? String) ?? (t["title"] as? String) ?? name
      if desc.isEmpty { desc = name }
      out.append(ToolSpec(name: "\(config.name).\(name)", source: config.name, kind: .mcp, description: desc,
                          inputSchemaJSON: (t["inputSchema"]).map { JSON.string($0) },
                          outputSchemaJSON: (t["outputSchema"]).map { JSON.string($0) }, readOnly: readOnly, destructive: destructive))
    }
    return out
  }

  func call(tool: String, arguments: [String: Any], context: AdapterContext) async -> AdapterOutput {
    let c: MCPClient
    do { c = try await connect() } catch { return .fail("environment: \(String(describing: error).replacingOccurrences(of: "environment: ", with: ""))") }
    var params: [String: Any] = ["name": tool, "arguments": arguments]
    if let tp = context.traceparent { params["_meta"] = ["traceparent": tp] }
    let r = await c.request("tools/call", params, timeout: config.timeout)
    if let e = r["error"] as? [String: Any] {
      let msg = (e["message"] as? String) ?? "error"
      let code = e["code"] as? Int ?? 0
      if code == -32000 || code == -32001 { return .fail("environment: mcp \(config.name): \(msg)") }
      return .fail("mcp error \(code): \(msg)")
    }
    guard let res = r["result"] as? [String: Any] else { return .fail("mcp \(config.name): empty answer") }
    if (res["resultType"] as? String) == "input_required" { return .fail("mcp \(config.name): the server asked for more input (multi round-trip requests are not supported)") }
    let text = ((res["content"] as? [[String: Any]]) ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
    var result: Any = res["structuredContent"] ?? JSON.parse(text) ?? ["text": text]
    if !(result is [String: Any]) && !(result is [Any]) { result = ["value": result] }
    if (res["isError"] as? Bool) == true {
      // `environment:` text = the backend is down, not a test failure; the engine blocks the run on that prefix.
      return .fail(text.hasPrefix("environment:") ? text : (text.isEmpty ? "mcp tool reported an error" : text), result: result)
    }
    return AdapterOutput(ok: true, result: result, error: nil)
  }

  func shutdown() async { await session.stop() }
}
