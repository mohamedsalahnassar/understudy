import CoreGraphics
import CryptoKit
import Foundation
import GovernanceKit
import ImageIO
import PDFKit
import Testing
import UnderstudyCore
@testable import ReportKit

@Suite struct ISO29119Tests {
  /// failed fixture plus a typed password and a token in the environment.
  static func failedRun() -> RunResult {
    var r = Fixtures.failed
    var typed = Fixtures.step(9, "And", "I enter \"Hunter2-typed-secret\" into the \"Password\" field", lane: .memory, ms: 100, shot: 11)
    typed.message = "typed Hunter2-typed-secret"
    r.scenarios[1].steps.insert(typed, at: 2)
    r.environment["note"] = "uses Hunter2-typed-secret"
    r.runId = "run-failed-1"
    return r
  }
  static func passedRun() -> RunResult { var r = Fixtures.passed; r.runId = "run-passed-1"; return r }
  static func blockedRun() -> RunResult { var r = BlockedReportTests.blockedRun(); r.runId = "run-blocked-1"; return r }

  static func tmp() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("iso29119-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
  }
  static func text(_ data: Data) throws -> (PDFDocument, String) {
    let doc = try #require(PDFDocument(data: data))
    return (doc, doc.string ?? "")
  }
  static func incidentCount(_ text: String) -> Int {
    text.components(separatedBy: "Incident IR-").count - 1
  }

  @Test func headingsPagesAndFooterOnEveryPage() throws {
    let dir = try Self.tmp(); defer { try? FileManager.default.removeItem(at: dir) }
    let data = ISO29119Report.render([ISO29119Run(result: Self.failedRun(), dir: dir)])
    let (doc, text) = try Self.text(data)
    for h in ISO29119.completionHeadings + ISO29119.incidentHeadings { #expect(text.contains(h), "missing heading \(h)") }
    #expect(doc.pageCount >= 4)
    for i in 0..<doc.pageCount {
      let page = (doc.page(at: i)?.string ?? "").replacingOccurrences(of: "\n", with: " ")
      #expect(page.contains(ISO29119.footerNote), "page \(i + 1) has no disclaimer")
      #expect(page.contains("of \(doc.pageCount)"))
    }
  }

  @Test func incidentCountIsFailedPlusBlocked() throws {
    let dir = try Self.tmp(); defer { try? FileManager.default.removeItem(at: dir) }
    let runs = [Self.passedRun(), Self.failedRun(), Self.blockedRun()].map { ISO29119Run(result: $0, dir: dir) }
    let (_, text) = try Self.text(ISO29119Report.render(runs))
    #expect(Self.incidentCount(text) == 2)
    #expect(ISO29119Builder.incidents(runs).count == 2)
    let (_, one) = try Self.text(ISO29119Report.render([runs[0]]))
    #expect(Self.incidentCount(one) == 0)
    #expect(one.contains("None recorded") || one.contains("Complete: all planned steps"))
    // an error counts as failed; a skipped run without a block does not
    var err = Self.passedRun(); err.status = .error
    var skipped = Self.passedRun(); skipped.status = .skipped
    #expect(ISO29119Builder.isIncident(err) && !ISO29119Builder.isIncident(skipped))
  }

  @Test func noTypedSecretOrEnvironmentToken() throws {
    let dir = try Self.tmp(); defer { try? FileManager.default.removeItem(at: dir) }
    let (_, text) = try Self.text(ISO29119Report.render([ISO29119Run(result: Self.failedRun(), dir: dir)]))
    for secret in ["Hunter2-typed-secret", "tok-must-not-appear", "secret-must-not-appear", "password-must-not-appear", "bob@example.com"] {
      #expect(!text.contains(secret), "\(secret) leaked")
    }
    // positive control: a non-secret environment value is in the same text
    #expect(text.contains("2.2.0"))
    #expect(text.contains("Welcome back, Bob"))       // assertion text is kept
  }

  @Test func severityAndPriorityRules() {
    func step(_ d: DeviationKind, _ c: ChangeKind? = nil) -> StepResult {
      var s = Fixtures.step(1, "Then", "x", lane: nil, ms: 1, status: .failed, deviation: d)
      s.change = c.map { ChangeClassification(kind: $0, reason: "r", classifier: "rule: t") }
      return s
    }
    let a = IncidentRules.assess(step: step(.assertionFailed), blocked: nil)
    #expect(a.severity == .major && a.priority == .high)
    let r = IncidentRules.assess(step: step(.elementNotFound, .regression), blocked: nil)
    #expect(r.severity == .major)
    let up = IncidentRules.assess(step: step(.elementNotFound, .renamed), blocked: nil)
    #expect(up.severity == .minor && up.priority == .low)
    #expect(IncidentRules.assess(step: step(.elementNotFound), blocked: nil).severity == .medium)
    #expect(IncidentRules.assess(step: step(.infrastructure), blocked: nil).severity == .minor)
    #expect(IncidentRules.assess(step: nil, blocked: BlockedReason(kind: .environment, message: "m")).priority == .high)
    #expect(IncidentRules.assess(step: nil, blocked: BlockedReason(kind: .policy, message: "m")).severity == .minor)
  }

  // MARK: manifest on the cover

  static func manifest(_ id: String) -> RunManifest {
    RunManifest(runId: id, createdAt: Date(timeIntervalSince1970: 1_797_757_200), engineVersion: "t", playbookPath: "p", playbookSHA256: "0", policy: "local")
  }
  static func cover(_ dir: URL, _ trusted: [Curve25519.Signing.PublicKey]) throws -> String {
    try Self.text(ISO29119Report.render([ISO29119Run(result: Self.passedRun(), dir: dir)], options: ISO29119Options(trustedKeys: trusted))).1
      .replacingOccurrences(of: "\n", with: " ")
  }
  static func put(_ value: some Encodable, _ dir: URL, signed: Bool = false) throws {
    try CanonicalJSON.encode(value).write(to: dir.appendingPathComponent(signed ? ManifestFiles.signed : ManifestFiles.unsigned))
  }

  @Test func manifestStates() throws {
    let key = Curve25519.Signing.PrivateKey(), other = Curve25519.Signing.PrivateKey()
    let dir = try Self.tmp(); defer { try? FileManager.default.removeItem(at: dir) }
    #expect(try Self.cover(dir, []).contains("No manifest in the run folder"))

    try Self.put(Self.manifest("run-passed-1"), dir)
    #expect(try Self.cover(dir, []).contains("Present, unsigned"))
    try Data("late".utf8).write(to: dir.appendingPathComponent("extra.txt"))
    #expect(try Self.cover(dir, []).contains("not in the manifest: extra.txt"))
    try FileManager.default.removeItem(at: dir.appendingPathComponent("extra.txt"))

    let signed = try SignedDocument.sign(Self.manifest("run-passed-1"), with: key)
    try? FileManager.default.removeItem(at: dir.appendingPathComponent(ManifestFiles.unsigned))
    try Self.put(signed, dir, signed: true)
    let ok = try Self.cover(dir, [key.publicKey])
    #expect(ok.contains("Signature verified against a supplied trusted key") && ok.contains(signed.keyId) && ok.contains("matches this run"))
    let none = try Self.cover(dir, [])
    #expect(none.contains("NOT verified") && !none.contains("Signature verified"))
    let wrong = try Self.cover(dir, [other.publicKey])
    #expect(wrong.contains("NOT verified") && wrong.contains("did not verify"))

    try Self.put(try SignedDocument.sign(Self.manifest("some-other-run"), with: key), dir, signed: true)
    #expect(try Self.cover(dir, [key.publicKey]).contains("DOES NOT MATCH"))

    // a tampered payload does not verify
    var forged = signed; forged.payload.policy = "frontier"
    try Self.put(forged, dir, signed: true)
    #expect(try Self.cover(dir, [key.publicKey]).contains("NOT verified"))
  }

  // MARK: files

  @Test func writerOptionAndFrameEvidence() throws {
    let dir = try Self.tmp(); defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir.appendingPathComponent("steps"), withIntermediateDirectories: true)
    // a frame for the failing step (step 4 of the failed scenario is shot 10)
    let ctx = CGContext(data: nil, width: 400, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 400, height: 800))
    let png = NSMutableData()
    let dest = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil); CGImageDestinationFinalize(dest)
    try (png as Data).write(to: dir.appendingPathComponent("steps/010.png"))

    try ReportWriter.write(Self.failedRun(), runDir: dir, extra: try ExtraReports.parse("iso29119"))
    let pdf = dir.appendingPathComponent(ISO29119.fileName)
    let data = try Data(contentsOf: pdf)
    let (_, text) = try Self.text(data)
    #expect(text.contains("steps/010.png"))
    #expect(data.count < 200_000)
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(ISO29119.suiteFileName).path))
    // not asked for: not written
    let dir2 = try Self.tmp(); defer { try? FileManager.default.removeItem(at: dir2) }
    try ReportWriter.write(Self.failedRun(), runDir: dir2)
    #expect(!FileManager.default.fileExists(atPath: dir2.appendingPathComponent(ISO29119.fileName).path))
    #expect(throws: (any Error).self) { try ExtraReports.parse("iso9999") }
  }

  @Test func suiteFolder() throws {
    let suite = try Self.tmp(); defer { try? FileManager.default.removeItem(at: suite) }
    for (n, r) in [("a-passed", Self.passedRun()), ("b-failed", Self.failedRun()), ("c-blocked", Self.blockedRun())] {
      let d = suite.appendingPathComponent(n)
      try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
      let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601
      try e.encode(r).write(to: d.appendingPathComponent("result.json"))
    }
    let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
    let url = try ISO29119Report.writeSuite(loading: { try d.decode(RunResult.self, from: Data(contentsOf: $0.appendingPathComponent("result.json"))) },
                                            suiteDir: suite, options: ISO29119Options())
    let (_, text) = try Self.text(Data(contentsOf: url))
    #expect(Self.incidentCount(text) == 2)
    #expect(text.contains("run-failed-1") && text.contains("run-blocked-1"))
  }
}
