import Testing
import Foundation
@testable import GovernanceKit

func auditScratchDir(_ name: String = "audit") -> URL {
  let u = FileManager.default.temporaryDirectory.appendingPathComponent("gov-\(name)-\(UUID().uuidString)", isDirectory: true)
  try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
  return u
}

private func filled(_ n: Int = 5) throws -> AuditChain {
  let chain = AuditChain(directory: auditScratchDir().appendingPathComponent("audit"))
  for i in 1...n { try chain.append(kind: "test", actor: "alice@example.com", subject: "s\(i)", detail: ["n": "\(i)"]) }
  return chain
}

private func rewrite(_ chain: AuditChain, _ f: (inout [String]) -> Void) throws {
  var lines = try String(contentsOf: chain.file, encoding: .utf8).split(separator: "\n").map(String.init)
  f(&lines)
  try (lines.joined(separator: "\n") + "\n").write(to: chain.file, atomically: true, encoding: .utf8)
}

/// All evidence tests share process-wide switches (`Audit.configure`, `Identity.override`), so they run one at a time.
@Suite(.serialized) struct EvidenceSuite {}

func useTestIdentity() { Identity.override = RecordedIdentity(name: "alice@example.com", source: "git-email") }

extension EvidenceSuite {
  @Test func chainLinksRecordsAndVerifies() throws {
    let chain = try filled()
    let v = try chain.verify()
    #expect(v.ok)
    #expect(v.records == 5)
    let r = try chain.records()
    #expect(r.map(\.seq) == [1, 2, 3, 4, 5])
    #expect(r[0].prevHash == AuditChain.genesis)
    #expect(r[1].prevHash == r[0].hash)
    #expect(v.head == r[4].hash)
    #expect(try AuditChain.hash(of: r[2]) == r[2].hash)
  }

  @Test func editedRecordIsDetected() throws {
    let chain = try filled()
    try rewrite(chain) { $0[2] = $0[2].replacingOccurrences(of: "\"s3\"", with: "\"s3-forged\"") }
    let v = try chain.verify()
    #expect(!v.ok)
    #expect(v.problems.contains { $0.kind == .edited && $0.line == 3 })
  }

  @Test func editedRecordWithFixedHashBreaksTheNextLink() throws {
    let chain = try filled()
    var r = try chain.records()
    r[1].subject = "forged"
    r[1].hash = try AuditChain.hash(of: r[1])
    try rewrite(chain) { $0[1] = String(decoding: try! CanonicalJSON.encode(r[1]), as: UTF8.self) }
    let v = try chain.verify()
    #expect(v.problems.contains { $0.kind == .brokenLink && $0.line == 3 })
  }

  @Test func deletedRecordIsDetected() throws {
    let chain = try filled()
    try rewrite(chain) { $0.remove(at: 2) }
    let v = try chain.verify()
    #expect(!v.ok)
    #expect(v.problems.contains { $0.kind == .deleted })
  }

  @Test func reorderedRecordsAreDetected() throws {
    let chain = try filled()
    try rewrite(chain) { $0.swapAt(1, 2) }
    let v = try chain.verify()
    #expect(!v.ok)
    #expect(v.problems.contains { $0.kind == .reordered })
    #expect(!v.problems.contains { $0.kind == .deleted })
  }

  @Test func truncatedTailIsDetectedOnlyWithAnAnchor() throws {
    let chain = try filled()
    let head = try #require(try chain.head())
    try rewrite(chain) { $0.removeLast(2) }
    #expect(try chain.verify().ok)           // nothing anchors the lost records: the chain alone cannot know
    let v = try chain.verify(anchors: [AuditChain.Anchor(hash: head, source: "manifest.json")])
    #expect(!v.ok)
    #expect(v.problems.contains { $0.kind == .truncated })
    #expect(v.anchorsChecked == 1)
  }

  @Test func anchorInsideTheChainPasses() throws {
    let chain = try filled()
    let mid = try chain.records()[2].hash
    #expect(try chain.verify(anchors: [AuditChain.Anchor(hash: mid, source: "m")]).ok)
  }

  @Test func unreadableAndNonCanonicalLinesFail() throws {
    let chain = try filled(3)
    try rewrite(chain) { $0[1] = "not json" }
    #expect(try chain.verify().problems.contains { $0.kind == .unreadable && $0.line == 2 })
    #expect(throws: Error.self) { try chain.records() }
    let chain2 = try filled(3)
    try rewrite(chain2) { $0[1] = $0[1].replacingOccurrences(of: "{", with: "{ ", options: [], range: $0[1].startIndex..<$0[1].index(after: $0[1].startIndex)) }
    #expect(try chain2.verify().problems.contains { $0.kind == .notCanonical })
  }

  @Test func twoWritersDoNotLoseOrRepeatRecords() throws {
    let chain = AuditChain(directory: auditScratchDir().appendingPathComponent("audit"))
    let group = DispatchGroup()
    for w in 0..<4 {
      DispatchQueue.global().async(group: group) {
        for i in 0..<25 { _ = try? chain.append(kind: "w\(w)", actor: "a", subject: "\(i)") }   // each call opens its own file description
      }
    }
    group.wait()
    let v = try chain.verify()
    #expect(v.ok, "\(v.problems)")
    #expect(v.records == 100)
  }

  @Test func appendRefusesAfterATornTail() throws {
    let chain = try filled(2)
    let h = try FileHandle(forWritingTo: chain.file); try h.seekToEnd(); try h.write(contentsOf: Data("{\"seq\":3".utf8)); try h.close()
    #expect(throws: Error.self) { try chain.append(kind: "x", actor: "a", subject: "s") }
    #expect(!(try chain.verify().ok))
  }

  @Test func onePlaceApiIsInertUntilConfigured() throws {
    Audit.configure(directory: nil)
    #expect(Audit.append(kind: "policy", subject: "p") == nil)
    let dir = auditScratchDir().appendingPathComponent("audit")
    Audit.configure(directory: dir)
    defer { Audit.configure(directory: nil) }
    useTestIdentity()
    let r = try #require(Audit.append(kind: "egress", subject: "run-1", detail: ["decision": "blocked"]))
    #expect(r.actor == "alice@example.com")
    #expect(r.detail["identity"] == "self-asserted")
    #expect(r.detail["identitySource"] == "git-email")
    #expect(try AuditChain(directory: dir).verify().ok)
  }

  @Test func appendIfEnabledNeedsTheAuditFolder() throws {
    let work = auditScratchDir().appendingPathComponent(".understudy")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    #expect(Audit.appendIfEnabled(workDir: work, kind: "approval", subject: "p-1") == nil)
    #expect(!FileManager.default.fileExists(atPath: work.appendingPathComponent("audit").path))
    _ = try AuditChain(directory: work.appendingPathComponent("audit")).append(kind: "policy", actor: "a", subject: "init")
    let r = try #require(Audit.appendIfEnabled(workDir: work, kind: "approval", subject: "p-1", detail: ["playbook": "demo"]))
    #expect(r.seq == 2 && r.kind == "approval")
  }

  @Test func longDetailValuesAreClipped() throws {
    let chain = AuditChain(directory: auditScratchDir().appendingPathComponent("audit"))
    let r = try chain.append(kind: "k", actor: "a", subject: "s", detail: ["big": String(repeating: "x", count: 5000)])
    #expect(r.detail["big"]!.count <= AuditChain.maxDetailValue + 1)
  }

  @Test func exportJSONLAndCEFAndSince() throws {
    let chain = AuditChain(directory: auditScratchDir().appendingPathComponent("audit"))
    try chain.append(kind: "run.start", actor: "a|b", subject: "r=1", detail: ["k": "v=1\nx"], at: Date(timeIntervalSince1970: 1_700_000_000))
    try chain.append(kind: "guard", actor: "a", subject: "r", detail: ["decision": "blocked"], at: Date(timeIntervalSince1970: 1_800_000_000))
    let recs = try chain.records()
    let jsonl = try AuditExport.render(recs, format: .jsonl)
    #expect(jsonl.split(separator: "\n").count == 2)
    #expect(try CanonicalJSON.decoder().decode(AuditRecord.self, from: Data(jsonl.split(separator: "\n")[0].utf8)).hash == recs[0].hash)
    let cef = try AuditExport.render(recs, format: .cef)
    let first = String(cef.split(separator: "\n")[0])
    #expect(first.hasPrefix("CEF:0|understudy|understudy|"))
    #expect(first.contains("|run.start|run.start|3|"))
    #expect(first.contains("suser=a|b"))                  // pipes are only special in the header
    #expect(first.contains("cs1=r\\=1"))                  // = is escaped in the extension
    #expect(first.contains("v\\=1\\nx"))                    // newline never leaves a record on one line
    #expect(cef.split(separator: "\n")[1].contains("|guard|guard|6|"))
    let since = try #require(AuditExport.parseSince("2025-01-01"))
    #expect(try AuditExport.render(recs, format: .jsonl, since: since).split(separator: "\n").count == 1)
    #expect(AuditExport.parseSince("2025-01-01T00:00:00Z") != nil)
  }
}
