// Tamper-evident audit log: append-only JSONL of `AuditRecord`s, each hash-chained to the one before.
// "Tamper-evident" means an edit, a deletion or a reorder inside the chain is detected. A chain nobody has anchored can still
// be truncated at its tail or rewritten wholesale by someone who can write the file; run manifests carry the head hash they
// saw (`RunManifest.auditHead`), and a signed manifest makes that anchor trustworthy. See docs/guide/organisations.md.
import Foundation
import CryptoKit
import UnderstudyCore

// MARK: - Chain

public struct AuditChain: Sendable {
  public static let genesis = String(repeating: "0", count: 64)
  public static let maxDetailValue = 1000

  public let directory: URL
  public var file: URL { directory.appendingPathComponent("audit.jsonl") }
  public init(directory: URL) { self.directory = directory }

  /// `<project>/.understudy/audit` for a run output root `<project>/.understudy/runs`.
  public static func directory(besideRunsAt outputRoot: URL) -> URL {
    outputRoot.standardizedFileURL.deletingLastPathComponent().appendingPathComponent("audit", isDirectory: true)
  }

  /// sha256 of the canonical JSON of the record with `hash` empty.
  public static func hash(of record: AuditRecord) throws -> String {
    var r = record; r.hash = ""
    return CanonicalJSON.sha256Hex(try CanonicalJSON.encode(r))
  }

  /// Appends one record. Two processes may append at once: an exclusive `flock` covers reading the last record and writing
  /// the next, so the head is never cached and sequence numbers never repeat.
  @discardableResult
  public func append(kind: String, actor: String, subject: String, detail: [String: String] = [:], at: Date = Date()) throws -> AuditRecord {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fd = open(file.path, O_RDWR | O_CREAT | O_APPEND, 0o644)
    guard fd >= 0 else { throw UnderstudyError("audit.open", "cannot open \(file.path): \(String(cString: strerror(errno)))") }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw UnderstudyError("audit.lock", "cannot lock \(file.path)") }
    defer { flock(fd, LOCK_UN) }

    let last = try Self.lastLine(fd)
    var seq = 1, prev = Self.genesis
    if let last {
      guard let r = try? CanonicalJSON.decoder().decode(AuditRecord.self, from: last) else {
        throw UnderstudyError("audit.corrupt", "the last record of \(file.path) cannot be read; run `audit verify` before appending")
      }
      seq = r.seq + 1; prev = r.hash
    }
    var clipped = detail
    for (k, v) in detail where v.count > Self.maxDetailValue { clipped[k] = String(v.prefix(Self.maxDetailValue)) + "…" }
    var record = AuditRecord(seq: seq, at: Date(timeIntervalSince1970: at.timeIntervalSince1970.rounded(.down)), kind: kind, actor: actor,
                             subject: subject, detail: clipped, prevHash: prev)
    record.hash = try Self.hash(of: record)
    var line = try CanonicalJSON.encode(record)
    line.append(0x0A)
    let written = line.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
    guard written == line.count else { throw UnderstudyError("audit.write", "short write to \(file.path)") }
    fsync(fd)
    return record
  }

  /// The last line of the file (without its newline), or nil for an empty file. Throws if the file does not end in a newline.
  static func lastLine(_ fd: Int32) throws -> Data? {
    var st = stat()
    guard fstat(fd, &st) == 0 else { return nil }
    let size = Int(st.st_size)
    guard size > 0 else { return nil }
    var window = min(size, 64 * 1024)
    while true {
      var buf = [UInt8](repeating: 0, count: window)
      let n = pread(fd, &buf, window, off_t(size - window))
      guard n == window else { throw UnderstudyError("audit.read", "cannot read the audit log") }
      guard buf.last == 0x0A else { throw UnderstudyError("audit.corrupt", "the audit log does not end with a complete record; run `audit verify`") }
      let body = buf.dropLast()
      if let nl = body.lastIndex(of: 0x0A) { return Data(body[(nl + 1)...]) }
      if window == size { return Data(body) }
      window = min(size, window * 4)
    }
  }

  // MARK: Reading

  public struct Line: Sendable { public var number: Int; public var raw: Data; public var record: AuditRecord? }

  public func lines() throws -> [Line] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    let data = try Data(contentsOf: file)
    var out: [Line] = []
    var number = 0
    for slice in data.split(separator: 0x0A, omittingEmptySubsequences: false).dropLast(data.last == 0x0A ? 1 : 0) {
      number += 1
      let raw = Data(slice)
      out.append(Line(number: number, raw: raw, record: try? CanonicalJSON.decoder().decode(AuditRecord.self, from: raw)))
    }
    return out
  }

  /// Parsed records; an unreadable line throws rather than being skipped.
  public func records() throws -> [AuditRecord] {
    try lines().map { l in
      guard let r = l.record else { throw UnderstudyError("audit.corrupt", "line \(l.number) of \(file.path) is not an audit record") }
      return r
    }
  }

  public func head() throws -> String? { try lines().last?.record?.hash }

  // MARK: Verifying

  public struct Problem: Hashable, Sendable, CustomStringConvertible {
    public enum Kind: String, Sendable { case unreadable, notCanonical, edited, deleted, reordered, brokenLink, truncated }
    public var kind: Kind
    public var line: Int?
    public var message: String
    public var description: String { (line.map { "line \($0): " } ?? "") + "\(kind.rawValue): \(message)" }
  }
  public struct Anchor: Hashable, Sendable {
    public var hash: String
    public var source: String                // e.g. the manifest path
    public init(hash: String, source: String) { self.hash = hash; self.source = source }
  }
  public struct Verification: Sendable {
    public var ok: Bool { problems.isEmpty }
    public var records: Int
    public var head: String?
    public var problems: [Problem]
    public var anchorsChecked: Int
  }

  /// Checks every line: it parses, is in canonical form, hashes to its own `hash`, carries the next sequence number and
  /// points at the stored hash of the line before. Each `anchor` (a head hash a manifest saw) must occur in the chain: if it
  /// does not, the tail was cut off or the chain was replaced.
  public func verify(anchors: [Anchor] = []) throws -> Verification {
    var problems: [Problem] = []
    var expectedSeq = 1, prev = Self.genesis
    var seen = Set<String>()
    var gaps: [(line: Int, from: Int, to: Int)] = []
    let all = try lines()
    let present = Set(all.compactMap { $0.record?.seq })
    for l in all {
      guard let r = l.record else { problems.append(Problem(kind: .unreadable, line: l.number, message: "not an audit record")); continue }
      if let canon = try? CanonicalJSON.encode(r), canon != l.raw {
        problems.append(Problem(kind: .notCanonical, line: l.number, message: "record \(r.seq) is not in canonical form"))
      }
      if (try? Self.hash(of: r)) != r.hash {
        problems.append(Problem(kind: .edited, line: l.number, message: "record \(r.seq) does not match its hash"))
      }
      if r.seq > expectedSeq {
        gaps.append((l.number, expectedSeq, r.seq - 1)); expectedSeq = r.seq + 1
      } else if r.seq < expectedSeq {
        problems.append(Problem(kind: .reordered, line: l.number, message: "record \(r.seq) is out of order or repeated"))
      } else {
        if r.prevHash != prev { problems.append(Problem(kind: .brokenLink, line: l.number, message: "record \(r.seq) does not follow the record before it")) }
        expectedSeq += 1
      }
      prev = r.hash
      seen.insert(r.hash)
    }
    // A gap that a later line fills is a reorder; a gap nothing fills is a deletion.
    for g in gaps {
      let missing = (g.from...g.to).filter { !present.contains($0) }
      if !missing.isEmpty {
        problems.append(Problem(kind: .deleted, line: g.line, message: "\(missing.count) record(s) missing before record \(g.to + 1) (seq \(missing.map(String.init).joined(separator: ", ")))"))
      } else {
        problems.append(Problem(kind: .reordered, line: g.line, message: "records \(g.from)–\(g.to) appear later in the file"))
      }
    }
    for a in Set(anchors) where !seen.contains(a.hash) {
      problems.append(Problem(kind: .truncated, line: nil, message: "head \(a.hash.prefix(12))… seen by \(a.source) is not in the chain: the tail was cut off or the chain was replaced"))
    }
    return Verification(records: all.count, head: all.last?.record?.hash, problems: problems.sorted { ($0.line ?? .max) < ($1.line ?? .max) },
                        anchorsChecked: Set(anchors).count)
  }
}

// MARK: - Recorded identity

public struct RecordedIdentity: Hashable, Sendable {
  public var name: String
  public var source: String                  // "git-email" or "macos-user"
  /// Without single sign-on this is whatever the machine says: recorded, never authenticated.
  public var assertion: String { "self-asserted" }
}

public enum Identity {
  nonisolated(unsafe) private static var cache: [String: RecordedIdentity] = [:]
  private static let lock = NSLock()
  /// Tests set this; it wins over git and the macOS user.
  nonisolated(unsafe) public static var override: RecordedIdentity?

  /// `git config user.email` as seen from `directory` (so a repository's own setting wins), else the macOS user name.
  public static func recorded(near directory: URL? = nil) -> RecordedIdentity {
    if let o = override { return o }
    let key = directory?.path ?? ""
    lock.lock(); defer { lock.unlock() }
    if let c = cache[key] { return c }
    var found = RecordedIdentity(name: NSUserName(), source: "macos-user")
    if let email = gitEmail(in: directory), !email.isEmpty { found = RecordedIdentity(name: email, source: "git-email") }
    cache[key] = found
    return found
  }

  private static func gitEmail(in directory: URL?) -> String? {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = (directory.map { ["-C", $0.path] } ?? []) + ["config", "user.email"]
    let out = Pipe()
    p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

// MARK: - One-line API

public enum Audit {
  nonisolated(unsafe) private static var configured: AuditChain?
  private static let lock = NSLock()

  /// Turns the chain on for this process and says where it lives. Without it (and without an `audit/` folder next to the run
  /// output) `append` does nothing, so a checkout with no policy or key behaves exactly as before.
  public static func configure(directory: URL?) { lock.withLock { configured = directory.map(AuditChain.init(directory:)) } }
  public static func configure(projectRoot: URL) {
    configure(directory: projectRoot.appendingPathComponent(Brand.workDirName).appendingPathComponent("audit", isDirectory: true))
  }
  public static var chain: AuditChain? { lock.withLock { configured } }
  public static var isConfigured: Bool { chain != nil }

  /// The call everything else uses. Returns the record, or nil when the chain is not configured or the write failed (a
  /// failure is reported once on stderr and never stops a run).
  @discardableResult
  public static func append(kind: String, actor: String? = nil, subject: String, detail: [String: String] = [:], at: Date = Date()) -> AuditRecord? {
    guard let chain else { return nil }
    return append(to: chain, kind: kind, actor: actor, subject: subject, detail: detail, at: at)
  }

  /// For call sites that only know the work folder (`<project>/.understudy`), such as accepting a proposal: writes only when
  /// the chain is configured or `<workDir>/audit/audit.jsonl` already exists (`understudy audit init`, or a signed run).
  @discardableResult
  public static func appendIfEnabled(workDir: URL, kind: String, actor: String? = nil, subject: String, detail: [String: String] = [:]) -> AuditRecord? {
    if let c = chain { return append(to: c, kind: kind, actor: actor, subject: subject, detail: detail) }
    let dir = workDir.appendingPathComponent("audit", isDirectory: true)
    guard FileManager.default.fileExists(atPath: dir.appendingPathComponent("audit.jsonl").path) else { return nil }
    return append(to: AuditChain(directory: dir), kind: kind, actor: actor, subject: subject, detail: detail)
  }

  @discardableResult
  public static func append(to chain: AuditChain, kind: String, actor: String? = nil, subject: String, detail: [String: String] = [:], at: Date = Date()) -> AuditRecord? {
    let id = Identity.recorded(near: chain.directory.deletingLastPathComponent().deletingLastPathComponent())
    var d = detail
    if d["identity"] == nil { d["identity"] = id.assertion }
    if actor == nil, d["identitySource"] == nil { d["identitySource"] = id.source }
    do { return try chain.append(kind: kind, actor: actor ?? id.name, subject: subject, detail: d, at: at) } catch {
      fputs("warning: audit log not written: \(error)\n", stderr)
      return nil
    }
  }
}

// MARK: - SIEM export

public enum AuditExport {
  public enum Format: String, Sendable, CaseIterable { case jsonl, cef }

  public static func parseSince(_ text: String) -> Date? {
    let f = ISO8601DateFormatter()
    if let d = f.date(from: text) { return d }
    f.formatOptions = [.withFullDate]
    return f.date(from: text)
  }

  /// One line per record. `jsonl` is the canonical record itself; `cef` is ArcSight Common Event Format, version 0.
  public static func render(_ records: [AuditRecord], format: Format, since: Date? = nil) throws -> String {
    let chosen = records.filter { since == nil || $0.at >= since! }
    switch format {
    case .jsonl: return try chosen.map { String(decoding: try CanonicalJSON.encode($0), as: UTF8.self) + "\n" }.joined()
    case .cef: return chosen.map { cef($0) + "\n" }.joined()
    }
  }

  static func cef(_ r: AuditRecord) -> String {
    let severity: Int
    switch r.kind {
    case "guard", "egress": severity = (r.detail["decision"] == "blocked" || (Int(r.detail["blocked"] ?? "0") ?? 0) > 0) ? 6 : 3
    case "policy": severity = 5
    default: severity = 3
    }
    let header = ["CEF:0", Brand.cliName, Brand.cliName, Brand.version, r.kind, r.kind, String(severity)].enumerated()
      .map { $0.offset == 0 ? $0.element : headerEscape($0.element) }.joined(separator: "|")
    let detail = r.detail.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
    let ext: [(String, String)] = [
      ("rt", String(Int(r.at.timeIntervalSince1970 * 1000))), ("suser", r.actor), ("externalId", String(r.seq)),
      ("cs1Label", "subject"), ("cs1", r.subject), ("cs2Label", "hash"), ("cs2", r.hash), ("cs3Label", "prevHash"), ("cs3", r.prevHash),
      ("cs4Label", "detail"), ("cs4", detail),
    ]
    return header + "|" + ext.map { "\($0.0)=\(extensionEscape($0.1))" }.joined(separator: " ")
  }

  static func headerEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "|", with: "\\|")
      .replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
  }
  static func extensionEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "=", with: "\\=")
      .replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\r", with: "\\n")
  }
}
