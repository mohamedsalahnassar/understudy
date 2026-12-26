import Foundation
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct StubServerTests {
  private func config(_ json: String) throws -> StubConfig { try #require(try StubConfig(json)) }
  private func ask(_ s: StubServer, _ method: String, _ path: String, body: String? = nil) async throws -> (Int, String) {
    var r = URLRequest(url: URL(string: s.url + path)!, timeoutInterval: 5)
    r.httpMethod = method; r.httpBody = body.map { Data($0.utf8) }
    let (d, resp) = try await URLSession.shared.data(for: r)
    return ((resp as! HTTPURLResponse).statusCode, String(decoding: d, as: UTF8.self))
  }

  @Test func answersInOrderAndCounts() async throws {
    let s = try StubServer(config(#"{"routes":[{"on":"POST /orders","status":503,"times":1},{"on":"POST /orders","status":201,"body":{"id":"A-1"}},{"on":"GET /items/*","body":"plain"}]}"#))
    try await s.start(); defer { s.stop() }
    #expect(try await ask(s, "POST", "/orders", body: "{}").0 == 503)
    let second = try await ask(s, "POST", "/orders?token=secret", body: String(repeating: "x", count: 200_000))
    #expect(second == (201, #"{"id":"A-1"}"#))
    #expect(try await ask(s, "GET", "/items/7/parts") == (200, "plain"))
    #expect(try await ask(s, "GET", "/nothing").0 == 404)
    #expect(s.count("POST", "/orders") == 2 && s.count("*", "*") == 4 && s.count("GET", "/orders") == 0)
    #expect(!s.calls.contains { $0.path.contains("secret") }, "a query can hold a token")
  }

  @Test func aDelayHasAUnitOrIsInMilliseconds() throws {
    let c = try config(#"{"routes":[{"on":"* *","delay":"1.5s"},{"on":"* *","delay":"200ms"},{"on":"* *","delay":"30"}]}"#)
    #expect(c.routes.map(\.delayMs) == [1500, 200, 30])
    #expect(throws: UnderstudyError.self) { try config(#"{"routes":[{"on":"* *","delay":"2h"}]}"#) }
  }

  @Test func canHangUp() async throws {
    let s = try StubServer(config(#"{"routes":[{"on":"* *","drop":true}]}"#))
    try await s.start(); defer { s.stop() }
    await #expect(throws: (any Error).self) { _ = try await ask(s, "GET", "/") }
    #expect(s.count("GET", "/") >= 1)
  }

  @Test func passesTheRestToTheUpstream() async throws {
    let real = try StubServer(config(#"{"routes":[{"on":"GET /real","headers":{"X-From":"real"},"body":{"n":1}}]}"#))
    try await real.start(); defer { real.stop() }
    let s = try StubServer(config(#"{"upstream":"\#(real.url)/","routes":[{"on":"GET /fake","body":"fake"}]}"#))
    try await s.start(); defer { s.stop() }
    #expect(try await ask(s, "GET", "/fake") == (200, "fake"))
    #expect(try await ask(s, "GET", "/real") == (200, #"{"n":1}"#))
    #expect(s.calls.map(\.by) == ["stub: GET /fake", "upstream"])
  }

  @Test func readsRequestsInPieces() {
    let whole = "POST /a?x=1 HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n5\r\nhello\r\n6;x=y\r\n world\r\n0\r\n\r\n"
    guard case let .complete(r) = HTTPMessage.request(Data(whole.utf8)) else { Issue.record("not read"); return }
    #expect(String(decoding: r.body, as: UTF8.self) == "hello world" && r.path == "/a" && r.target == "/a?x=1")
    for n in [1, 30, 60, whole.count - 6] { if case .partial = HTTPMessage.request(Data(whole.utf8.prefix(n))) {} else { Issue.record("\(n) bytes are not a request") } }
    if case .invalid = HTTPMessage.request(Data("nonsense\r\n\r\n".utf8)) {} else { Issue.record("accepted nonsense") }
  }

  @Test(arguments: [("[]", "must be a map"), (#"{"route":[]}"#, "unknown key"), (#"{"routes":[{"on":"/x"}]}"#, "a method and a path"), (#"{"routes":[{"on":"GET /x","statuss":1}]}"#, "unknown key"),
                    (#"{"routes":[{"on":"GET /x","status":99}]}"#, "100 to 599"), (#"{"routes":[{"on":"GET /x","pass":true}]}"#, "needs an `upstream`"), (#"{"upstream":"file:///etc"}"#, "http"),
                    (#"{"routes":[{"on":"GET /x","headers":{"A":"b\r\nC: d"}}]}"#, "line break")])
  func namesTheMistake(_ json: String, _ says: String) {
    do { _ = try StubConfig(json); Issue.record("accepted \(json)") } catch { #expect("\(error)".contains(says), "\(error)") }
  }

  @Test func theRunGivesTheAppTheAddressAndACheckCounts() async throws {
    let b = Bench()
    var p = Bench.playbook(then: ["I should see \"Success\"", "nothing was asked [quiet]"], extra: ["stubs": #"{"routes":[]}"#])
    p.meta.launchEnvironment = ["API": "{{stubs.url}}"]
    p.meta.assertions = ["quiet": TypedAssertion(tool: "app.requests", args: ["on": "* *"], expect: ["$.count": "0"])]
    #expect(RunSession.problems(p).isEmpty, "\(RunSession.problems(p))")
    let r = try await b.run(p)
    #expect(r.status == .passed, "\(r.scenarios[0].steps.compactMap(\.message))")
    #expect(b.device.launchEnvironments.first?["API"]?.hasPrefix("http://127.0.0.1:") == true)
    p.meta.assertions!["quiet"]!.expect = ["$.count": "1"]
    #expect(try await b.run(p).status == .failed)
    p.meta.extra = [:]
    #expect(RunSession.problems(p).count == 2, "a check and a launch setting that need stubs")
  }
}
