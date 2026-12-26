import Foundation
import Network
import Testing
import UnderstudyCore
@testable import ReportKit

@Suite struct OTelTraceTests {
  private func spans(_ r: RunResult = RichRun.build()) throws -> (doc: [String: Any], spans: [[String: Any]]) {
    let doc = try #require(try JSONSerialization.jsonObject(with: OTelTrace.render(r)) as? [String: Any])
    let rs = try #require((doc["resourceSpans"] as? [[String: Any]])?.first)
    let ss = try #require((rs["scopeSpans"] as? [[String: Any]])?.first)
    return (doc, try #require(ss["spans"] as? [[String: Any]]))
  }

  private func attr(_ s: [String: Any], _ key: String) -> Any? {
    let a = (s["attributes"] as? [[String: Any]])?.first { $0["key"] as? String == key }
    guard let v = a?["value"] as? [String: Any] else { return nil }
    return v["stringValue"] ?? v["intValue"] ?? v["boolValue"] ?? v["doubleValue"]
  }

  @Test func writesTraceFileAndHasOTLPShape() throws {
    let dir = RichRun.tempDir()
    try ReportWriter.write(RichRun.build(), runDir: dir, extra: [.otel])
    let data = try Data(contentsOf: dir.appendingPathComponent("trace.otlp.json"))
    let doc = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    let rs = try #require((doc["resourceSpans"] as? [[String: Any]])?.first)
    let res = try #require(rs["resource"] as? [String: Any])
    #expect((res["attributes"] as? [[String: Any]])?.contains { $0["key"] as? String == "service.name" } == true)
    let (_, all) = try spans()
    let hex32 = try #require(try? Regex("^[0-9a-f]{32}$")), hex16 = try #require(try? Regex("^[0-9a-f]{16}$"))
    for s in all {
      #expect((s["traceId"] as? String)?.wholeMatch(of: hex32) != nil)
      #expect((s["spanId"] as? String)?.wholeMatch(of: hex16) != nil)
      if let p = s["parentSpanId"] as? String { #expect(p.wholeMatch(of: hex16) != nil) }
      let a = Int(s["startTimeUnixNano"] as? String ?? "") ?? -1, b = Int(s["endTimeUnixNano"] as? String ?? "") ?? -2
      #expect(a > 0 && b >= a)
    }
    let ids = all.compactMap { $0["spanId"] as? String }
    #expect(Set(ids).count == ids.count, "span ids are unique")
    #expect(Set(all.compactMap { $0["traceId"] as? String }).count == 1)
  }

  @Test func treeIsRunScenarioStepToolAndReusesIdsSentToTools() throws {
    let (_, all) = try spans()
    let byId = Dictionary(uniqueKeysWithValues: all.map { ($0["spanId"] as! String, $0) })
    let roots = all.filter { $0["parentSpanId"] == nil }
    #expect(roots.count == 1)
    let root = roots[0]
    #expect(root["traceId"] as? String == RichRun.trace, "trace id is the one sent to tools")
    #expect(attr(root, "test.suite.name") as? String == "Login (sample data)")
    #expect(attr(root, "test.suite.run.status") as? String == "aborted")      // the run status is .error

    // the step that made a tool call has the span id the tool received; the call span is its child
    let step = try #require(byId[RichRun.stepSpan])
    #expect(attr(step, "understudy.step.index") as? String == "3")
    let scenario = try #require(byId[step["parentSpanId"] as! String])
    #expect((scenario["name"] as? String)?.hasPrefix("scenario Checkout") == true)
    #expect(scenario["parentSpanId"] as? String == root["spanId"] as? String)
    let call = try #require(all.first { $0["parentSpanId"] as? String == RichRun.stepSpan })
    #expect(call["name"] as? String == "tool shop-api.get_order")
    #expect(attr(call, "understudy.tool.attempts") as? String == "2")

    // setup, teardown and prerequisite calls hang off the root and keep their own span ids
    for id in ["1111111111111111", "2222222222222222", "3333333333333333"] {
      let s = try #require(byId[id], "span \(id)")
      #expect(attr(s, "understudy.tool.name") != nil)
    }
    #expect(byId["1111111111111111"]?["parentSpanId"] as? String == root["spanId"] as? String)
    let plan = try #require(byId[byId["3333333333333333"]!["parentSpanId"] as! String])
    #expect(plan["name"] as? String == "prerequisite user.logged_in")
    #expect(plan["parentSpanId"] as? String == root["spanId"] as? String)
  }

  @Test func attributesFollowSemconv() throws {
    let (_, all) = try spans()
    let scenarios = all.filter { ($0["name"] as? String)?.hasPrefix("scenario ") == true }
    #expect(scenarios.map { attr($0, "test.case.result.status") as? String } == ["pass", "fail", "fail"])
    #expect(attr(scenarios[0], "test.case.name") as? String == "Checkout [row 2]")
    #expect(attr(scenarios[2], "error.type") as? String == "agent_error")
    #expect(OTelTrace.suiteStatus(.passed) == "success" && OTelTrace.suiteStatus(.failed) == "failure")
    #expect(OTelTrace.suiteStatus(.skipped) == "skipped" && OTelTrace.suiteStatus(.error) == "aborted")
    #expect(OTelTrace.caseStatus(.skipped) == "skipped")
    // lane, memory hit and model facts on a step
    let step2 = try #require(all.first { attr($0, "understudy.step.index") as? String == "2" && attr($0, "understudy.model.name") != nil })
    #expect(attr(step2, "understudy.lane") as? String == "L1")
    #expect(attr(step2, "understudy.model.name") as? String == "mlx:Qwen3-VL-2B")
    #expect(attr(step2, "understudy.model.tokens.prompt") as? String == "900")
    #expect(attr(step2, "understudy.pending_review") as? Bool == true)
    let step1 = try #require(all.first { attr($0, "understudy.lane") as? String == "L0" })
    #expect(attr(step1, "understudy.memory_hit") as? Bool == true)
  }

  @Test func neverContainsSecretsOrTypedText() throws {
    var r = RichRun.build()
    r.environment["API_TOKEN"] = "tok-must-not-appear"
    let text = String(decoding: try OTelTrace.render(r), as: UTF8.self)
    #expect(!text.contains(RichRun.secret))
    #expect(!text.contains("tok-must-not-appear"))
    #expect(!text.contains("\"sku\""))          // tool arguments
    #expect(!text.contains("HTTP 500"))         // tool error text
    #expect(text.contains("I enter \\\"…\\\" into the \\\"…\\\" field") || text.contains("I enter \"…\" into the \"…\" field"))
  }

  @Test func quoteMasking() {
    #expect(OTelTrace.maskQuoted("I type \"a b\" and 'c'") == "I type \"…\" and '…'")
    #expect(OTelTrace.maskQuoted("open \"unterminated") == "open \"…")
    #expect(OTelTrace.maskQuoted("no quotes") == "no quotes")
  }

  @Test func withoutToolCallsIdsAreStableAndValid() throws {
    let r = Fixtures.passed
    let a = try OTelTrace.render(r), b = try OTelTrace.render(r)
    #expect(a == b)
    let (_, s) = try spans(r)
    #expect(s.count == 1 + 1 + r.scenarios[0].steps.count)
  }

  @Test func parseTraceparent() {
    #expect(OTelTrace.parse("00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")?.span == "00f067aa0ba902b7")
    #expect(OTelTrace.parse("00-00000000000000000000000000000000-00f067aa0ba902b7-01") == nil)
    #expect(OTelTrace.parse("garbage") == nil)
    #expect(OTelTrace.parse(nil) == nil)
  }

  // MARK: export

  @Test func exportIsRefusedOfflineAndOffTheMacUnderLocal() throws {
    #expect(throws: OTelExport.Refused.self) { try OTelExport.check(endpoint: "http://127.0.0.1:4318", policy: "offline") }
    #expect(throws: OTelExport.Refused.self) { try OTelExport.check(endpoint: "https://collector.example.com", policy: "local") }
    #expect(throws: OTelExport.Refused.self) { try OTelExport.check(endpoint: "ftp://x", policy: "frontier") }
    #expect(try OTelExport.check(endpoint: "http://localhost:4318", policy: "local").path == "/v1/traces")
    #expect(try OTelExport.check(endpoint: "https://collector.example.com/custom/path", policy: "frontier").path == "/custom/path")
    do { _ = try OTelExport.check(endpoint: "http://127.0.0.1:4318", policy: "offline") } catch {
      #expect("\(error)".contains("offline"))
    }
  }

  @Test func postsToAStubCollector() async throws {
    let stub = try Stub(status: 200)
    defer { stub.stop() }
    let r = RichRun.build()
    let code = try await OTelExport.post(r, to: "http://127.0.0.1:\(stub.port)")
    #expect(code == 200)
    let req = try #require(stub.requests.first)
    #expect(req.head.hasPrefix("POST /v1/traces "))
    #expect(req.head.lowercased().contains("content-type: application/json"))
    let doc = try #require(try JSONSerialization.jsonObject(with: req.body) as? [String: Any])
    #expect(doc["resourceSpans"] != nil)
    #expect(req.body == (try OTelTrace.render(r)))
  }

  @Test func aCollectorErrorIsReported() async throws {
    let stub = try Stub(status: 503)
    defer { stub.stop() }
    await #expect(throws: OTelExport.Refused.self) { try await OTelExport.post(RichRun.build(), to: "http://127.0.0.1:\(stub.port)") }
  }

  @Test func postRefusedOfflineSendsNothing() async throws {
    let stub = try Stub(status: 200)
    defer { stub.stop() }
    var r = RichRun.build(); r.modelPolicy = "offline"
    await #expect(throws: OTelExport.Refused.self) { try await OTelExport.post(r, to: "http://127.0.0.1:\(stub.port)") }
    try await Task.sleep(nanoseconds: 200_000_000)
    #expect(stub.requests.isEmpty)
  }
}

/// A tiny HTTP server on the loopback interface that records requests and answers a fixed status.
final class Stub: @unchecked Sendable {
  struct Request { var head: String; var body: Data }
  private let listener: NWListener
  private let lock = NSLock()
  private var seen: [Request] = []
  private let status: Int
  private(set) var port: UInt16 = 0

  var requests: [Request] { lock.withLock { seen } }

  init(status: Int) throws {
    self.status = status
    listener = try NWListener(using: .tcp, on: .any)
    let ready = DispatchSemaphore(value: 0)
    listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
    listener.newConnectionHandler = { [unowned self] c in self.handle(c) }
    listener.start(queue: .global())
    guard ready.wait(timeout: .now() + 5) == .success, let p = listener.port?.rawValue else { throw URLError(.cannotConnectToHost) }
    port = p
  }

  func stop() { listener.cancel() }

  private func handle(_ c: NWConnection) {
    c.start(queue: .global())
    var buf = Data()
    func more() {
      c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, done, err in
        if let data { buf.append(data) }
        if let r = buf.range(of: Data("\r\n\r\n".utf8)) {
          let head = String(decoding: buf[..<r.lowerBound], as: UTF8.self)
          var len = 0
          for line in head.split(whereSeparator: \.isNewline) where line.lowercased().hasPrefix("content-length:") {
            len = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
          }
          let body = Data(buf[r.upperBound...])
          if body.count >= len {
            lock.withLock { seen.append(Request(head: head, body: Data(body.prefix(len)))) }
            let reply = "HTTP/1.1 \(status) X\r\nContent-Length: 2\r\nConnection: close\r\n\r\n{}"
            c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in c.cancel() })
            return
          }
        }
        if done || err != nil { c.cancel() } else { more() }
      }
    }
    more()
  }
}
