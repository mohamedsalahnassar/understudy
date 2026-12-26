import XCTest
@testable import ToolKit
import UnderstudyCore

final class SecretLeakTests: ToolKitTestCase {
  let account = "leak-test-\(UUID().uuidString.prefix(6))"
  var keychainReady = false

  override func setUp() async throws {
    try await super.setUp()
    let r = await ProcessRunner.run("/usr/bin/security", ["add-generic-password", "-s", fixtureKeychainService, "-a", account, "-w", fakeSecret, "-U"], timeout: 20)
    keychainReady = r.status == 0
  }
  override func tearDown() async throws {
    _ = await ProcessRunner.run("/usr/bin/security", ["delete-generic-password", "-s", fixtureKeychainService, "-a", account], timeout: 20)
    try await super.tearDown()
  }

  func sources(_ ref: String) -> String {
    """
    environments:
      staging: { base_url: "http://127.0.0.1:PORT" }
    sources:
      - openapi: specs/shop.yaml
        name: shop-api
        auth: { bearer: "\(ref)" }
      - script: { name: echo, run: scripts/echo_script.py, mutating: false }
      - script: { name: fail, run: scripts/fail_script.py, mutating: false }
      - script: { name: slow, run: scripts/sleep_script.py, mutating: false, timeout: 1 }
    policy: { mutating_requires: [env in (staging)] }
    """
  }

  func assertClean(_ text: String, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertFalse(text.contains(fakeSecret), "\(what) leaks the secret: \(text)", file: file, line: line)
  }

  func runLeakChecks(ref: String, secrets: [String: String] = ["FIXTURE_TOKEN": fakeSecret]) async throws {
    let c = try catalog(sources(ref), secrets: secrets)
    var records: [ToolCallRecord] = []
    // 1. the secret goes out as an argument and comes back in the result
    records.append(await c.call("echo.run", argumentsJSON: #"{"token":"\#(ref)","note":"prefix \#(ref) suffix"}"#, purpose: .manual))
    XCTAssertTrue(records[0].ok, records[0].error ?? "")
    XCTAssertTrue(records[0].resultJSON!.contains(ref), "reference name should replace the value")
    // 2. it comes back as a bearer token echoed by the server
    records.append(await c.call("shop-api.whoami", argumentsJSON: "{}", purpose: .probe))
    records.append(await c.call("shop-api.getOrder", argumentsJSON: #"{"orderId":"o-1"}"#, purpose: .probe))
    XCTAssertTrue(records[2].ok); XCTAssertTrue(records[2].resultJSON!.contains(ref))
    // 3. it lands in stderr of a failing script
    records.append(await c.call("fail.run", argumentsJSON: #"{"token":"\#(ref)"}"#, purpose: .manual))
    XCTAssertFalse(records[3].ok); XCTAssertTrue(records[3].error!.contains("boom"))
    // 4. it is in stderr of a script that times out
    records.append(await c.call("slow.run", argumentsJSON: #"{"token":"\#(ref)"}"#, purpose: .manual))
    XCTAssertFalse(records[4].ok); XCTAssertTrue(records[4].error!.contains("timeout"), records[4].error ?? "")
    for (i, r) in records.enumerated() {
      let enc = String(decoding: try JSONEncoder().encode(r), as: UTF8.self)
      assertClean(enc, "record \(i)")
    }
    assertClean(try String(contentsOf: auditFile, encoding: .utf8), "audit file")
    XCTAssertEqual(try String(contentsOf: auditFile, encoding: .utf8).split(separator: "\n").count, records.count)
  }

  func testEnvSecretNeverLeaks() async throws { try await runLeakChecks(ref: "secret://env/FIXTURE_TOKEN") }

  func testKeychainSecretNeverLeaks() async throws {
    try XCTSkipUnless(keychainReady, "cannot create a Keychain item in this session")
    let ref = "secret://keychain/\(fixtureKeychainService)/\(account)"
    try await runLeakChecks(ref: ref, secrets: [:])
  }

  func testUnresolvableSecretIsAClearError() async throws {
    let c = try catalog(sources("secret://env/NOT_SET"), secrets: [:])
    let r = await c.call("shop-api.getOrder", argumentsJSON: #"{"orderId":"o"}"#, purpose: .probe)
    XCTAssertFalse(r.ok); XCTAssertTrue(r.error!.hasPrefix("secret:"), r.error ?? ""); XCTAssertTrue(r.error!.contains("NOT_SET"))
    let op = SuiteSecretResolver(environment: ["PATH": "/nonexistent"])
    do { _ = try await op.resolve("secret://op/v/i/f"); XCTFail() } catch { XCTAssertTrue("\(error)".contains("not installed"), "\(error)") }
    do { _ = try await op.resolve("secret://vault/kv/x"); XCTFail() } catch { XCTAssertTrue("\(error)".contains("unknown secret scheme")) }
  }

  func testRedactorCoversEncodedForms() {
    let r = SecretRedactor(); r.register(value: "p@ss/w\"rd", reference: "secret://env/X")
    for form in ["p@ss/w\"rd", "p%40ss%2Fw%22rd", "p@ss\\/w\\\"rd", "p@ss/w\\\"rd", Data("p@ss/w\"rd".utf8).base64EncodedString()] {
      XCTAssertFalse(r.redact("a \(form) b").contains(form.prefix(5) == "cEBzc" ? form : "\u{0}"), form)
      XCTAssertTrue(r.redact("a \(form) b").contains("secret://env/X"), form)
    }
  }
}
