import Foundation
import UnderstudyCore
@testable import UnderstudyMCP

/// Collects what the server writes.
final class Wire: @unchecked Sendable {
  private let lock = NSLock(); private var _messages: [JSONValue] = []
  var messages: [JSONValue] { lock.withLock { _messages } }
  func write(_ d: Data) { lock.withLock { _messages.append(try! JSONValue.parse(d)) } }
  func answer(_ id: JSONValue) -> JSONValue? { messages.first { $0["id"] == id } }
  func wait(for id: JSONValue) async throws -> JSONValue {
    for _ in 0..<500 { if let a = answer(id) { return a }; try await Task.sleep(nanoseconds: 10_000_000) }
    throw UnderstudyError("test", "no answer to \(id)")
  }
}

let modernMeta: JSONValue = ["io.modelcontextprotocol/protocolVersion": "2026-07-28", "io.modelcontextprotocol/clientCapabilities": [:]]

func request(_ id: JSONValue, _ method: String, _ params: [String: JSONValue] = [:], meta: JSONValue? = modernMeta) -> String {
  var p = params
  if let meta { p["_meta"] = meta }
  return JSONValue.object(["jsonrpc": "2.0", "id": id, "method": .string(method), "params": .object(p)]).text
}

func echoServer(_ wire: Wire, redact: @escaping @Sendable (String) -> String = { $0 }) -> MCPServer {
  let echo = Tool(name: "echo", title: "Echo", description: "", properties: ["text": ["type": "string"], "mode": ["type": "string", "enum": ["a", "b"]]],
                  required: ["text"], readOnly: true, destructive: false) { a, progress in
    progress(1, 2, "half way")
    return ToolResult(["said": a["text"]!])
  }
  let sleep = Tool(name: "sleep", title: "Sleep", description: "", properties: [:], required: [], readOnly: true, destructive: false) { _, _ in
    try await Task.sleep(nanoseconds: 60_000_000_000)
    return ToolResult("done")
  }
  return MCPServer(name: "test", title: "Test", version: "1", instructions: "", tools: [echo, sleep], redact: redact, write: wire.write)
}

let playbookText = """
---
id: demo
app:
  ios: com.example.demo
platforms: [ios]
---
# Feature: Demo

## Scenario: One

* Given the app is launched
* Then I should see "Hello"
"""

/// A project folder with one playbook, removed when the test ends.
final class Project {
  let url: URL
  init() throws {
    url = FileManager.default.temporaryDirectory.appendingPathComponent("mcp-test-\(UUID().uuidString)")
    try add("playbooks/demo\(Brand.playbookExtension)", playbookText)
  }
  deinit { try? FileManager.default.removeItem(at: url) }
  func add(_ path: String, _ text: String) throws {
    let u = url.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: u)
  }
}
