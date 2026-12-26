import Foundation
import Testing
@testable import UnderstudyMCP

@Suite struct ProtocolTests {
  let wire = Wire()

  @Test func modernClientsNeedNoHandshake() async throws {
    let s = echoServer(wire)
    s.receive(request("d", "server/discover"))
    let d = try #require(wire.answer("d")?["result"])
    #expect(d["supportedVersions"] == ["2026-07-28"])
    #expect(d["resultType"] == "complete")
    #expect(d["_meta"]?["io.modelcontextprotocol/serverInfo"]?["name"] == "test")
    s.receive(request(2, "tools/list"))
    let l = try #require(wire.answer(2)?["result"])
    #expect(l["tools"]?.array?.map { $0["name"] } == ["echo", "sleep"])
    #expect(l["ttlMs"] != nil && l["cacheScope"] != nil)
    s.receive(request(3, "tools/call", ["name": "echo", "arguments": ["text": "hi\nthere"]]))
    let c = try #require(try await wire.wait(for: 3)["result"])
    #expect(c["structuredContent"] == ["said": "hi\nthere"])
    #expect(c["isError"] == false)
  }

  @Test func legacyClientsInitializeFirst() async throws {
    let s = echoServer(wire)
    s.receive(request(1, "tools/list", meta: nil))
    #expect(wire.answer(1)?["error"]?["code"] == -32602)
    s.receive(request(2, "initialize", ["protocolVersion": "2025-06-18"], meta: nil))
    #expect(wire.answer(2)?["result"]?["protocolVersion"] == "2025-06-18")
    s.receive(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
    s.receive(request(3, "tools/list", meta: nil))
    #expect(wire.answer(3)?["result"]?["tools"] != nil)
    #expect(wire.answer(3)?["result"]?["resultType"] == nil)
    s.receive(request(4, "ping", meta: nil))
    #expect(wire.answer(4)?["result"] == [:])
    s.receive(request(5, "initialize", ["protocolVersion": "1999-01-01"], meta: nil))
    #expect(wire.answer(5)?["result"]?["protocolVersion"] == "2025-11-25")
  }

  @Test func wrongMessagesGetTheRightError() throws {
    let s = echoServer(wire)
    s.receive(request(1, "tools/list", meta: ["io.modelcontextprotocol/protocolVersion": "1900-01-01", "io.modelcontextprotocol/clientCapabilities": [:]]))
    #expect(wire.answer(1)?["error"]?["code"] == -32022)
    #expect(wire.answer(1)?["error"]?["data"]?["supported"] == ["2026-07-28"])
    s.receive(request(2, "tools/list", meta: ["io.modelcontextprotocol/protocolVersion": "2026-07-28"]))
    #expect(wire.answer(2)?["error"]?["code"] == -32602)
    s.receive(request(3, "prompts/list"))
    #expect(wire.answer(3)?["error"]?["code"] == -32601)
    s.receive(request(4, "tools/call", ["name": "nope"]))
    #expect(wire.answer(4)?["error"]?["code"] == -32602)
    let before = wire.messages.count
    s.receive("{oops")
    s.receive("[]")
    s.receive(#"{"jsonrpc":"2.0","id":null,"method":"ping"}"#)
    #expect(wire.messages[before...].map { $0["error"]?["code"] } == [-32700, -32600, -32600])
    s.receive(""); s.receive(#"{"jsonrpc":"2.0","method":"notifications/whatever"}"#); s.receive(#"{"jsonrpc":"2.0","id":9,"result":{}}"#)
    #expect(wire.messages.count == before + 3)
  }

  @Test func badArgumentsAreForTheModelToCorrect() async throws {
    let s = echoServer(wire)
    for (id, arguments, hint): (JSONValue, JSONValue, String) in [(1, [:], "`text` is required"), (2, ["text": 4], "type string"),
                                                                  (3, ["text": "x", "mode": "c"], "one of: a, b"), (4, ["text": "x", "more": 1], "unknown argument")] {
      s.receive(request(id, "tools/call", ["name": "echo", "arguments": arguments]))
      let r = try await wire.wait(for: id)["result"]
      #expect(r?["isError"] == true)
      #expect(r?["content"]?.array?.first?["text"]?.string?.contains(hint) == true)
    }
  }

  @Test func progressOnlyWhenAskedFor() async throws {
    let s = echoServer(wire)
    s.receive(request(1, "tools/call", ["name": "echo", "arguments": ["text": "x"]]))
    _ = try await wire.wait(for: 1)
    #expect(wire.messages.count == 1)
    guard case var .object(meta) = modernMeta else { return }
    meta["progressToken"] = "t"
    s.receive(request(2, "tools/call", ["name": "echo", "arguments": ["text": "x"]], meta: .object(meta)))
    _ = try await wire.wait(for: 2)
    #expect(wire.messages[1]["method"] == "notifications/progress")
    #expect(wire.messages[1]["params"] == ["progressToken": "t", "progress": 1, "total": 2, "message": "half way"])
  }

  @Test func cancelledRequestsGetNoAnswerAndTheEndStopsTheRest() async throws {
    let s = echoServer(wire), t0 = Date()
    let (lines, feed) = AsyncStream.makeStream(of: String.self)
    feed.yield(request(1, "tools/call", ["name": "sleep"]))
    feed.yield(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#)
    feed.yield(request(2, "tools/call", ["name": "sleep"]))
    feed.finish()
    try await s.serve(lines)
    #expect(wire.answer(1) == nil)
    #expect(wire.answer(2)?["result"]?["isError"] == true)
    #expect(Date().timeIntervalSince(t0) < 10)
  }

  @Test func secretsAreMaskedEverywhere() async throws {
    let s = echoServer(wire) { $0.replacingOccurrences(of: "hunter2", with: "••••") }
    s.receive(request(1, "tools/call", ["name": "echo", "arguments": ["text": "it is hunter2"]]))
    _ = try await wire.wait(for: 1)
    s.receive(request(2, "hunter2"))
    #expect(!wire.messages.contains { $0.text.contains("hunter2") })
  }
}
