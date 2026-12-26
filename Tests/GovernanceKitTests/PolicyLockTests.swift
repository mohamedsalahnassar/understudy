// Loading, verifying and applying the org policy lock. Never touches the real policy locations or the environment.
import CryptoKit
import Foundation
import Testing
import UnderstudyCore
@testable import GovernanceKit

struct PolicyFixture {
  let dir: URL
  let key = Curve25519.Signing.PrivateKey()
  init() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("t33-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }
  func remove() { try? FileManager.default.removeItem(at: dir) }

  var pubBase64: String { key.publicKey.rawRepresentation.base64EncodedString() }

  /// Writes a signed policy and its key folder; returns the policy file.
  @discardableResult
  func write(_ p: OrgPolicy, name: String = "org-policy.json", signer: Curve25519.Signing.PrivateKey? = nil, keys: Bool = true) throws -> URL {
    let url = dir.appendingPathComponent(name)
    try CanonicalJSON.encode(try SignedDocument.sign(p, with: signer ?? key)).write(to: url)
    if keys {
      let k = dir.appendingPathComponent(OrgPolicyLoader.keysFolder)
      try FileManager.default.createDirectory(at: k, withIntermediateDirectories: true)
      try Data((pubBase64 + "\n").utf8).write(to: k.appendingPathComponent("org.pub"))
    }
    return url
  }

  func locations(env: [String: String] = [:], managed: [URL] = [], user: URL? = nil) -> OrgPolicyLoader.Locations {
    .init(managedPlists: managed, userFile: user ?? dir.appendingPathComponent("absent-user.json"), environment: env)
  }
}

func policy(_ model: String = "offline", allow: [String] = ["loopback"], providers: [String] = [], deny: [String] = [],
            remote: Bool = false) -> OrgPolicy {
  OrgPolicy(organisation: "Test Bank", issuedAt: Date(timeIntervalSince1970: 1_800_000_000), modelPolicy: model,
            approvedProviders: providers, egressAllow: allow, denyActions: deny, allowRemoteSync: remote)
}

@Test func noPolicyAnywhereIsAbsent() throws {
  let f = try PolicyFixture(); defer { f.remove() }
  guard case .absent = OrgPolicyLoader.load(f.locations()) else { Issue.record("expected absent"); return }
  #expect(OrgPolicyLoad.absent.gate == nil)
}

@Test func envPolicyWithKeysNextToItLocks() throws {
  let f = try PolicyFixture(); defer { f.remove() }
  let url = try f.write(policy("local"))
  let load = OrgPolicyLoader.load(f.locations(env: [OrgPolicyLoader.policyEnv: url.path]))
  let lock = try #require(load.lock)
  #expect(lock.cap == .local)
  #expect(lock.hash.count == 64)
  #expect(lock.clamp(.frontier) == .local)
  #expect(lock.clamp(.auto) == .local)
  #expect(lock.clamp(.offline) == .offline)
}

@Test func userFileIsReadWhenNoEnv() throws {
  let f = try PolicyFixture(); defer { f.remove() }
  let url = try f.write(policy())
  #expect(OrgPolicyLoader.load(f.locations(user: url)).lock != nil)
}

@Test func managedPreferencesWinOverEnvAndUserFile() throws {
  let f = try PolicyFixture(); defer { f.remove() }
  let permissive = try f.write(policy("frontier", allow: ["*"], providers: ["codex"]), name: "permissive.json")
  let strict = try SignedDocument.sign(policy("offline"), with: f.key)
  let plist = f.dir.appendingPathComponent("managed.plist")
  let dict: [String: Any] = [OrgPolicyLoader.managedKey: String(decoding: try CanonicalJSON.encode(strict), as: UTF8.self),
                             OrgPolicyLoader.managedKeysKey: [f.pubBase64]]
  try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0).write(to: plist)
  let lock = try #require(OrgPolicyLoader.load(f.locations(env: [OrgPolicyLoader.policyEnv: permissive.path], managed: [plist], user: permissive)).lock)
  #expect(lock.cap == .offline)
  #expect(lock.source.hasPrefix("managed preferences"))
}

@Test func presentButUntrustedPoliciesFailClosed() throws {
  let f = try PolicyFixture(); defer { f.remove() }
  func invalid(_ l: OrgPolicyLoad) -> String? { if case let .invalid(_, r) = l { return r }; return nil }
  // signed by a key that is not trusted
  let other = try f.write(policy(), name: "other.json", signer: Curve25519.Signing.PrivateKey())
  #expect(invalid(OrgPolicyLoader.load(f.locations(env: [OrgPolicyLoader.policyEnv: other.path])))?.contains("does not verify") == true)
  // no keys at all
  let g = try PolicyFixture(); defer { g.remove() }
  let nokeys = try g.write(policy(), keys: false)
  #expect(invalid(OrgPolicyLoader.load(g.locations(env: [OrgPolicyLoader.policyEnv: nokeys.path])))?.contains("no trusted public key") == true)
  // env set, file missing
  #expect(invalid(OrgPolicyLoader.load(f.locations(env: [OrgPolicyLoader.policyEnv: f.dir.appendingPathComponent("nope.json").path]))) != nil)
  // tampered after signing
  let good = try f.write(policy(), name: "tampered.json")
  var text = try String(contentsOf: good, encoding: .utf8)
  text = text.replacingOccurrences(of: "\"modelPolicy\":\"offline\"", with: "\"modelPolicy\":\"frontier\"")
  try text.write(to: good, atomically: true, encoding: .utf8)
  #expect(invalid(OrgPolicyLoader.load(f.locations(env: [OrgPolicyLoader.policyEnv: good.path]))) != nil)
  // signed but meaningless
  let unknown = try f.write(policy("cloudy"), name: "unknown.json")
  #expect(invalid(OrgPolicyLoader.load(f.locations(env: [OrgPolicyLoader.policyEnv: unknown.path])))?.contains("modelPolicy") == true)
  // not JSON
  let junk = f.dir.appendingPathComponent("junk.json"); try Data("{".utf8).write(to: junk)
  #expect(invalid(OrgPolicyLoader.load(f.locations(env: [OrgPolicyLoader.policyEnv: junk.path]))) != nil)
}

@Test func invalidPolicyRefusesRunsAndEgress() throws {
  let load = OrgPolicyLoad.invalid(source: "/x", reason: "bad")
  try PolicyContext.$scoped.withValue(load) {
    #expect(throws: UnderstudyError.self) { try PolicyContext.cap(.offline) }
    let r = try #require(PolicyContext.gate).decide(channel: .http, destination: "http://127.0.0.1:1", component: "t")
    #expect(r.decision == .blocked)
  }
}

@Test func capLowersAndNotes() throws {
  let lock = OrgPolicyLock(document: try SignedDocument.sign(policy("local"), with: Curve25519.Signing.PrivateKey()), source: "t")
  try PolicyContext.$scoped.withValue(.locked(lock)) {
    let (p, note) = try PolicyContext.cap(.frontier)
    #expect(p == .local)
    #expect(note?.contains("lowered") == true)
    #expect(try PolicyContext.cap(.offline).note == nil)
  }
  // No policy: nothing changes.
  try PolicyContext.$scoped.withValue(.absent) {
    let r = try PolicyContext.cap(.frontier)
    #expect(r.policy == .frontier && r.note == nil)
  }
}

@Test func gateDecisions() {
  let g = PolicyEgressGate(policy: policy("frontier", allow: ["loopback", "*.bank.internal", "process:python3"], providers: ["claude"]))
  func d(_ c: EgressRecord.Channel, _ s: String) -> EgressRecord.Decision { g.decide(channel: c, destination: s, component: "t").decision }
  #expect(d(.http, "http://127.0.0.1:8790/x") == .allowed)
  #expect(d(.http, "http://127.4.5.6/x") == .allowed)
  #expect(d(.http, "http://[::1]:80/") == .allowed)
  #expect(d(.http, "http://localhost:1") == .allowed)
  #expect(d(.http, "https://api.bank.internal/v1") == .allowed)
  #expect(d(.http, "https://example.com/") == .blocked)
  #expect(d(.http, "http://127.0.0.1.evil.com/") == .blocked)
  #expect(d(.otlp, "http://collector.example.com:4318") == .blocked)
  #expect(d(.modelDownload, "https://huggingface.co/x") == .blocked)
  #expect(d(.process, "claude") == .allowed)
  #expect(d(.process, "/usr/local/bin/codex") == .blocked)        // not approved
  #expect(d(.process, "python3 -I tool.py") == .allowed)          // process:python3
  #expect(d(.mcp, "node") == .blocked)
  #expect(d(.process, "gh") == .blocked)
  #expect(d(.git, "/tmp/repo.git") == .allowed)
  #expect(d(.git, "file:///tmp/repo.git") == .allowed)
  #expect(d(.git, "https://github.com/a/b.git") == .blocked)
  #expect(d(.git, "git@github.com:a/b.git") == .blocked)
  let offline = PolicyEgressGate(policy: policy("offline"))
  #expect(offline.decide(channel: .process, destination: PolicyEgressGate.sidecar, component: "t").decision == .blocked)
  #expect(offline.decide(channel: .process, destination: "claude", component: "t").decision == .blocked)
  let local = PolicyEgressGate(policy: policy("local"))
  #expect(local.decide(channel: .process, destination: PolicyEgressGate.sidecar, component: "t").decision == .allowed)
}

@Test func recordsAreRedactedAndCounted() throws {
  let f = try PolicyFixture(); defer { f.remove() }
  let g = PolicyEgressGate(policy: policy())
  _ = g.check(channel: .http, destination: "https://user:pw@example.com/p?token=abc", component: "t")   // before attach: pending
  let file = f.dir.appendingPathComponent("egress.jsonl")
  g.log.attach(file)
  _ = g.check(channel: .http, destination: "http://127.0.0.1:1/", component: "t")
  let rs = EgressLog.read(file)
  #expect(rs.count == 2)
  #expect(rs[0].destination == "https://example.com/p")
  #expect(!(try String(contentsOf: file, encoding: .utf8)).contains("pw"))
  #expect(g.log.counts() == ["attempted": 2, "blocked": 1, "allowed": 1])
}

@Test func redirectsAreCheckedAndBlockedTargetsCancelled() {
  let g = PolicyEgressGate(policy: policy())
  let guardian = EgressRedirectGuard(gate: g, channel: .http, component: "t")
  let task = URLSession.shared.dataTask(with: URL(string: "http://127.0.0.1:1/")!)   // never resumed
  let resp = HTTPURLResponse(url: URL(string: "http://127.0.0.1:1/")!, statusCode: 302, httpVersion: nil, headerFields: nil)!
  func follow(_ to: String) -> URLRequest? {
    var out: URLRequest?
    guardian.urlSession(URLSession.shared, task: task, willPerformHTTPRedirection: resp,
                        newRequest: URLRequest(url: URL(string: to)!)) { out = $0 }
    return out
  }
  #expect(follow("http://127.0.0.1:2/next") != nil)
  #expect(follow("https://example.com/elsewhere") == nil)
  #expect(g.log.counts() == ["attempted": 2, "blocked": 1, "allowed": 1])
  #expect(g.log.records.last?.component == "t (redirect)")
}
