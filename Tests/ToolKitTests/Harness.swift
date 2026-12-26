import XCTest
@testable import ToolKit
import UnderstudyCore

let fakeSecret = "FAKE-SECRET-7f3a"
let fixtureKeychainService = "understudy-fixture-test"

func fixtureURL(_ name: String) -> URL {
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures").appendingPathComponent(name)
}

/// Starts the Python HTTP fixture and builds a throw-away `.suite` folder around the fixtures.
class ToolKitTestCase: XCTestCase {
  var server: Process?
  var port = 0
  var dir: URL!
  var runDir: URL!

  override func setUp() async throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("toolkit-test-\(UUID().uuidString)")
    runDir = dir.appendingPathComponent("run")
    try FileManager.default.createDirectory(at: dir.appendingPathComponent(".suite"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("specs"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("scripts"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: fixtureURL("shop.yaml"), to: dir.appendingPathComponent("specs/shop.yaml"))
    for s in ["echo_script.py", "fail_script.py", "sleep_script.py", "bad_script.py", "mcp_server.py"] {
      try? FileManager.default.copyItem(at: fixtureURL(s), to: dir.appendingPathComponent("scripts/\(s)"))
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = ["python3", fixtureURL("server.py").path]
    let pipe = Pipe(); p.standardOutput = pipe
    try p.run()
    server = p
    var buf = Data()
    while !buf.contains(10) { let d = pipe.fileHandleForReading.availableData; if d.isEmpty { break }; buf.append(d) }
    port = Int(String(decoding: buf, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    XCTAssertGreaterThan(port, 0, "fixture server did not start")
    try writeTools(standardYAML())
  }

  override func tearDown() async throws {
    server?.terminate(); server = nil
    try? FileManager.default.removeItem(at: dir)
  }

  var auditFile: URL { runDir.appendingPathComponent("tools.jsonl") }

  func writeTools(_ yaml: String) throws {
    try yaml.replacingOccurrences(of: "PORT", with: "\(port)").write(to: dir.appendingPathComponent(".suite/tools.yaml"), atomically: true, encoding: .utf8)
  }

  static let defaultSources = """
  sources:
    - openapi: specs/shop.yaml
      name: shop-api
      auth: { bearer: "secret://env/FIXTURE_TOKEN" }
    - script: { name: echo, run: scripts/echo_script.py, inputs: { user: string, points: int }, outputs: { balance: int }, mutating: false }
  """

  func catalog(_ yaml: String? = nil, env: String? = nil, approvals: [String] = [], secrets: [String: String] = ["FIXTURE_TOKEN": fakeSecret],
               traceparent: String? = nil) throws -> SuiteToolCatalog {
    if let yaml { try writeTools(yaml) }
    return try SuiteToolCatalog.discover(ToolCatalogOptions(searchFrom: dir.appendingPathComponent("a/b"), environment: env, approvals: approvals,
                                                             auditURL: auditFile, traceparent: traceparent,
                                                             secrets: SuiteSecretResolver(environment: secrets)))
  }

  func standardYAML(policy: String = "policy:\n  read_only_by_default: true\n  mutating_requires: [env in (staging, uat)]\n") -> String {
    """
    environments:
      staging: { base_url: "http://127.0.0.1:PORT" }
      prod: { base_url: "http://127.0.0.1:PORT" }
    \(Self.defaultSources)
    \(policy)
    """
  }
}
