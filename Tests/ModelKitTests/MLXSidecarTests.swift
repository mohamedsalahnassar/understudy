import Foundation
import Testing
import UnderstudyCore
@testable import ModelKit

/// Answers the sidecar's HTTP API in-process.
final class StubProtocol: URLProtocol {
  struct Seen { var path: String; var body: [String: Any]; var timeout: Double }
  nonisolated(unsafe) static var token = ""
  nonisolated(unsafe) static var answers: [String: (Int, String)] = [:]
  nonisolated(unsafe) static var seen: [Seen] = []

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}
  override func startLoading() {
    let path = request.url!.path
    var data = request.httpBody ?? Data()
    if data.isEmpty, let stream = request.httpBodyStream {
      stream.open()
      var buffer = [UInt8](repeating: 0, count: 65536)
      while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { data.append(contentsOf: buffer[0..<n]) }
      stream.close()
    }
    let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    Self.seen.append(Seen(path: path, body: body, timeout: request.timeoutInterval))
    let (status, text) = Self.answers[path] ?? (404, #"{"error":"not found"}"#)
    let nonce = request.value(forHTTPHeaderField: "X-Sidecar-Nonce") ?? ""
    let proof = MLXSidecar.proof(Self.token, "response:\(nonce):\(status):", body: Data(text.utf8))
    let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                   headerFields: ["X-Sidecar-Proof": proof])!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: Data(text.utf8))
    client?.urlProtocolDidFinishLoading(self)
  }

  static func sidecar(_ answers: [String: (Int, String)]) -> MLXSidecar {
    Self.answers = ["/health": (200, #"{"ok":true,"service":"model-sidecar","loaded_model":null}"#)]
      .merging(answers) { _, new in new }
    Self.seen = []
    let c = URLSessionConfiguration.ephemeral
    c.protocolClasses = [StubProtocol.self]
    let client = MLXSidecar(port: 8765, environment: [:], session: URLSession(configuration: c))
    Self.token = client.launchToken
    return client
  }
}

private func context(_ text: String, notes: String? = nil, data: [String: String] = [:]) -> StepContext {
  StepContext(step: PlaybookStep(keyword: .when, effectiveKeyword: .when, text: text, line: 1), scenario: "s",
              meta: PlaybookMeta(id: "p", data: data, notes: notes), tree: loginScreen, history: ["before"])
}

private let shot = Screenshot(png: Data([1, 2, 3]), pixelWidth: 1206, pixelHeight: 2622, scale: 3, captureMs: 1)
private let screen = Point(x: 402, y: 874)

// One suite, serialised: the stub is shared state.
@Suite(.serialized) struct SidecarClientTests {
  @Test func rejectsForeignHealth() async {
    let client = StubProtocol.sidecar([:])
    StubProtocol.token = "different-launch"
    #expect(await client.health() == nil)
  }

  @Test func twoRunsAtOnceEachGetAServer() async throws {
    let env = [ModelEnv.name("PYTHON"): "/usr/bin/python3"]
    let a = MLXSidecar(environment: env), b = MLXSidecar(environment: env)
    defer { a.stop(); b.stop() }
    async let one: Void = a.ensureRunning()
    async let two: Void = b.ensureRunning()
    _ = try await (one, two)
    #expect(a.port != b.port)
    #expect(await a.health()?.ok == true)
    a.stop()
    #expect(await b.health()?.ok == true)
  }

  @Test func authenticatesRealChildWithoutLoadingAModel() async throws {
    let port = Int.random(in: 49152...65535)
    let client = MLXSidecar(port: port, environment: [ModelEnv.name("PYTHON"): "/usr/bin/python3"])
    defer { client.stop() }
    try await client.ensureRunning()
    #expect(await client.health()?.ok == true)
    let reply: TreeResponse = try await client.post("tree", [:], timeout: 2)
    #expect(reply.action == "none")
    let other = MLXSidecar(port: port)
    #expect(await other.health() == nil)
    let first = client.launchToken
    client.stop()
    try await client.ensureRunning()
    #expect(first != client.launchToken)
    #expect(await client.health()?.ok == true)
  }

  @Test func treeAnswersBecomeActions() async throws {
    let sidecar = StubProtocol.sidecar(["/tree": (200, #"{"action":"tap","ref":"e9","latency_ms":1}"#)])
    let (intent, usage) = try await sidecar.treeDecider.decide(context("I submit the form", notes: "n", data: ["email": "a@b.c"]))
    #expect(intent == .act([PlannedAction(kind: .tap, ref: "e9", identifier: "button-LOGIN", label: "LOGIN")]))
    #expect(usage.provider == "mlx:Qwen3-VL-2B-Instruct-4bit" && usage.lane == .tree && usage.latencyMs > 0)
    let sent = try #require(StubProtocol.seen.first { $0.path == "/tree" })
    #expect(sent.body["step"] as? String == "I submit the form")
    #expect((sent.body["tree_text"] as? String)?.contains("@e9 button \"LOGIN\" id=button-LOGIN") == true)
    #expect((sent.body["notes"] as? String)?.hasPrefix("Test data: email=a@b.c") == true)
    #expect(sent.body["history"] as? [String] == ["before"])
    #expect(sent.timeout == 20)
  }

  @Test func otherTreeActions() {
    let ctx = context("I enter my email")
    #expect(intent(from: TreeResponse(action: "type", ref: "@e7", text: "a@b.c"), ctx)
      == .act([PlannedAction(kind: .type, ref: "e7", identifier: "input-email", label: "Email", text: "a@b.c")]))
    #expect(intent(from: TreeResponse(action: "scroll", text: "down"), context("I scroll to the bottom, down"))
      == .act([PlannedAction(kind: .scroll, text: "down")]))
    #expect(intent(from: TreeResponse(action: "scroll", text: "left"), context("I swipe the cards left"))
      == .act([PlannedAction(kind: .swipe, text: "left")]))
    #expect(intent(from: TreeResponse(action: "assert"), context("I should see it"))
      == .assert(Assertion(kind: .freeform, statement: "I should see it")))
    for bad in [TreeResponse(action: "tap", ref: "e99"), TreeResponse(action: "none"), TreeResponse(action: "type", ref: "e7")] {
      if case .unsupported = intent(from: bad, ctx) {} else { Issue.record("\(bad) should be unsupported") }
    }
  }

  @Test func groundingConvertsPixelsToPoints() async throws {
    let sidecar = StubProtocol.sidecar(["/ground": (200, #"{"x":603.0,"y":1215.0}"#)])
    let (point, usage) = try await sidecar.visionGrounder.ground(instruction: "I tap Login", screenshot: shot, screenSize: screen)
    #expect(point == Point(x: 201, y: 405))
    #expect(usage.lane == .vision && usage.provider == "mlx:MAI-UI-2B-4bit")
    let sent = try #require(StubProtocol.seen.first { $0.path == "/ground" })
    #expect(sent.body["width"] as? Int == 1206 && sent.body["image_b64"] as? String == "AQID")
    #expect(sent.timeout == 30)
  }

  @Test func groundingCanFindNothing() async throws {
    let sidecar = StubProtocol.sidecar(["/ground": (200, #"{"x":null,"y":null}"#)])
    let (point, _) = try await sidecar.visionGrounder.ground(instruction: "x", screenshot: shot, screenSize: screen)
    #expect(point == nil)
    #expect(devicePoint(x: 5000, y: 10, shot, screen) == nil)
  }

  @Test func judgeAndErrors() async throws {
    var sidecar = StubProtocol.sidecar(["/judge": (200, #"{"passed":false,"reason":"no dialog"}"#)])
    let claim = Assertion(kind: .freeform, statement: "a dialog is open")
    let (v, usage) = try await sidecar.judge.judge(claim, tree: loginScreen, screenshot: nil)
    #expect(!v.passed && v.reason == "no dialog" && usage.lane == .judge)
    #expect(StubProtocol.seen.last?.body["image_b64"] == nil)

    sidecar = StubProtocol.sidecar(["/judge": (500, #"{"error":"boom"}"#)])
    await #expect(throws: UnderstudyError.self) { _ = try await sidecar.judge.judge(claim, tree: loginScreen, screenshot: nil) }

    sidecar = StubProtocol.sidecar(["/health": (200, #"{"ok":true,"service":"something else"}"#)])
    await #expect(throws: UnderstudyError.self) { try await sidecar.ensureRunning() }
  }

  @Test func locations() {
    let sidecar = MLXSidecar(environment: [:])
    #expect(sidecar.port == 8765)
    #expect(MLXSidecar.free(0) != nil)
    #expect(sidecar.pythonPath.hasSuffix("Library/Application Support/\(Brand.supportDirName)/venv/bin/python"))
    #expect(sidecar.scriptPath?.hasSuffix("sidecar/server.py") == true)
    let prefix = Brand.cliName.uppercased()
    let other = MLXSidecar(environment: ["\(prefix)_PYTHON": "/p", "\(prefix)_SIDECAR": "/s.py", "\(prefix)_SIDECAR_PORT": "9100"])
    #expect(other.pythonPath == "/p" && other.scriptPath == "/s.py" && other.port == 9100)
  }
}
