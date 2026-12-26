// Egress gate: the one implementation of `EgressGate`. Every egress-capable path asks it before it connects
// or spawns; with no org policy there is no gate and nothing is recorded (today's behaviour).
import Foundation
import UnderstudyCore

// MARK: - Log

/// Appends `EgressRecord`s as JSON lines to `<run dir>/egress.jsonl`. Records made before a file is attached are kept
/// and written when it is.
public final class EgressLog: @unchecked Sendable {
  private let lock = NSLock()
  private var url: URL?
  private var pending: [EgressRecord] = []
  private var all: [EgressRecord] = []
  private var notes: [String] = []

  public init() {}

  /// Starts a new run's log: earlier records that were never written stay pending and are written here.
  public func attach(_ url: URL) {
    lock.withLock {
      self.url = url
      all = pending
      for r in pending { write(r, to: url) }
      pending = []
    }
  }
  /// Stops writing to the current file (end of a run). Later records wait for the next attach.
  public func detach() { lock.withLock { url = nil; all = [] } }

  public func append(_ r: EgressRecord) {
    lock.withLock {
      if let url { all.append(r); write(r, to: url) } else { pending.append(r) }
    }
  }

  /// Records of the attached file (or the pending ones when nothing is attached).
  public var records: [EgressRecord] { lock.withLock { url == nil ? pending : all } }
  public var file: URL? { lock.withLock { url } }

  /// attempted / blocked / allowed, as in `RunResult.egress` and `RunManifest.egress`.
  public func counts() -> [String: Int] { Self.counts(records) }
  public static func counts(_ rs: [EgressRecord]) -> [String: Int] {
    ["attempted": rs.count, "blocked": rs.filter { $0.decision == .blocked }.count, "allowed": rs.filter { $0.decision == .allowed }.count]
  }

  /// Notes for the run's warnings (e.g. "the model policy was lowered"); taken once.
  public func note(_ s: String) { lock.withLock { notes.append(s) } }
  public func takeNotes() -> [String] { lock.withLock { defer { notes = [] }; return notes } }

  private func write(_ r: EgressRecord, to url: URL) {
    guard var line = try? CanonicalJSON.encode(r) else { return }
    line.append(0x0A)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let h = try? FileHandle(forWritingTo: url) { defer { try? h.close() }; h.seekToEndOfFile(); h.write(line) } else { try? line.write(to: url) }
  }

  public static func read(_ url: URL) -> [EgressRecord] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").compactMap { try? CanonicalJSON.decoder().decode(EgressRecord.self, from: Data($0.utf8)) }
  }
}

// MARK: - The gate

/// Decides from an `OrgPolicy`:
/// - `http`, `otlp`, `modelDownload`: the host must match `egressAllow` (`loopback` = 127.0.0.0/8, ::1, localhost;
///   `*` = anything; otherwise a case-insensitive host glob such as `*.bank.internal`).
/// - `process` and `mcp` (a child that could reach the network by itself, which no in-process allowlist can fence).
///   The named cases below apply only to the engine's own children, never to a ToolKit source with the same name:
///   `codex` and `claude` only when `modelPolicy` allows the cloud and the provider is in `approvedProviders`;
///   `mlx-sidecar` (our own loopback server, `HF_HUB_OFFLINE=1`) when `modelPolicy` is local or above;
///   `ios-test-helper` (our own UI-test bundle on the simulator, loopback only) always;
///   `git` and `gh` only with `allowRemoteSync`; anything else (MCP servers, script tools) only when `egressAllow`
///   names it as `process:<name glob>` or holds `*`.
/// - `git` (a remote a git command will talk to): local paths and `file://` are allowed; anything else needs `allowRemoteSync`.
public final class PolicyEgressGate: EgressGate, @unchecked Sendable {
  public let policy: OrgPolicy?
  public let closedReason: String?
  public let log: EgressLog

  public init(policy: OrgPolicy, log: EgressLog = EgressLog()) { self.policy = policy; self.closedReason = nil; self.log = log }
  private init(closed reason: String) { policy = nil; closedReason = reason; log = EgressLog() }
  /// Refuses everything: used when a policy is present but invalid.
  public static func closed(reason: String) -> PolicyEgressGate { PolicyEgressGate(closed: reason) }

  public static let modelCLIs: Set<String> = ["codex", "claude"]
  public static let sidecar = "mlx-sidecar"
  /// The engine's own UI-test bundle on the simulator; it listens on 127.0.0.1 only.
  public static let testHelper = "ios-test-helper"

  /// Decides and records.
  public func check(channel: EgressRecord.Channel, destination: String, component: String) -> EgressRecord {
    let r = decide(channel: channel, destination: destination, component: component)
    log.append(r)
    return r
  }

  /// Decides without recording (for validating options before anything runs).
  public func decide(channel: EgressRecord.Channel, destination: String, component: String) -> EgressRecord {
    let dest = Self.redact(destination)
    func out(_ ok: Bool, _ why: String) -> EgressRecord {
      EgressRecord(at: Date(), channel: channel, destination: dest, decision: ok ? .allowed : .blocked, reason: why, component: component)
    }
    guard let p = policy else { return out(false, closedReason ?? "no policy") }
    let tier = ModelTier.rank(p.modelPolicy) ?? 0
    switch channel {
    case .http, .otlp, .modelDownload:
      let host = Self.host(of: destination)
      if let rule = Self.matchHost(host, p.egressAllow) { return out(true, "host \(host) matches egressAllow \"\(rule)\"") }
      return out(false, "host \(host) is not in egressAllow \(p.egressAllow)")
    case .process, .mcp:
      let name = Self.executableName(destination)
      // The special names are the engine's own children. A tool source (ToolKit) never gets their allowances, even when
      // its command is called codex, claude, mlx-sidecar, git or gh: it needs `process:<name>`.
      let ownChild = !component.hasPrefix("ToolKit.")
      if ownChild, Self.modelCLIs.contains(name) {
        if tier < 2 { return out(false, "\(name) sends data to a cloud model; the org policy caps models at \(p.modelPolicy)") }
        guard p.approvedProviders.contains(where: { $0.lowercased() == name }) else {
          return out(false, "\(name) is not in approvedProviders \(p.approvedProviders)")
        }
        return out(true, "\(name) is an approved provider under \(p.modelPolicy)")
      }
      if ownChild, name == Self.sidecar {
        return tier >= 1 ? out(true, "local model server on 127.0.0.1 with HF_HUB_OFFLINE=1")
          : out(false, "local models are not allowed: the org policy caps models at \(p.modelPolicy)")
      }
      if ownChild, name == Self.testHelper { return out(true, "our own UI-test reader on the simulator, loopback only") }
      if ownChild, name == "git" || name == "gh" {
        return p.allowRemoteSync ? out(true, "allowRemoteSync is true") : out(false, "\(name) talks to a remote and allowRemoteSync is false")
      }
      if let rule = p.egressAllow.first(where: { $0 == "*" || ($0.hasPrefix("process:") && fnmatch(String($0.dropFirst(8)), name, FNM_CASEFOLD) == 0) }) {
        return out(true, "egressAllow \"\(rule)\" allows the child process \(name)")
      }
      return out(false, "child process \(name) could reach the network by itself and egressAllow has no \"process:\(name)\"")
    case .git:
      if Self.isLocalRemote(destination) { return out(true, "local repository, no network") }
      return p.allowRemoteSync ? out(true, "allowRemoteSync is true") : out(false, "remote \(dest) is not local and allowRemoteSync is false")
    }
  }

  // MARK: helpers

  /// `https://user:token@host/path?q` → `https://host/path`: no credentials or query strings in the log.
  static func redact(_ s: String) -> String {
    guard s.contains("://"), var c = URLComponents(string: s) else { return s }
    c.user = nil; c.password = nil; c.query = nil; c.fragment = nil
    return c.string ?? s
  }

  public static func host(of destination: String) -> String {
    if destination.contains("://"), let h = URLComponents(string: destination)?.host { return h.lowercased() }
    var h = destination
    if h.hasPrefix("["), let end = h.firstIndex(of: "]") { return String(h[h.index(after: h.startIndex)..<end]).lowercased() }
    if h.filter({ $0 == ":" }).count == 1, let colon = h.firstIndex(of: ":") { h = String(h[..<colon]) }   // host:port
    return h.lowercased()
  }

  public static func isLoopback(_ host: String) -> Bool {
    let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if h == "localhost" || h == "::1" || h == "0:0:0:0:0:0:0:1" { return true }
    let parts = h.split(separator: ".")
    return parts.count == 4 && parts[0] == "127" && parts.allSatisfy { UInt8($0) != nil }
  }

  static func matchHost(_ host: String, _ allow: [String]) -> String? {
    allow.first { rule in
      let r = rule.trimmingCharacters(in: .whitespaces).lowercased()
      if r.hasPrefix("process:") { return false }
      if r == "*" { return true }
      if r == "loopback" { return isLoopback(host) }
      return fnmatch(r, host, FNM_CASEFOLD) == 0
    }
  }

  static func executableName(_ s: String) -> String {
    let first = s.split(separator: " ").first.map(String.init) ?? s
    return (first as NSString).lastPathComponent.lowercased()
  }

  /// A path, `file://` or `~`: git reads it from disk. `host:path` (scp form) and any other URL scheme are remote.
  public static func isLocalRemote(_ s: String) -> Bool {
    if s.hasPrefix("file://") { return true }
    if s.contains("://") || s.hasPrefix("git@") { return false }
    if s.hasPrefix("/") || s.hasPrefix(".") || s.hasPrefix("~") { return true }
    if let colon = s.firstIndex(of: ":"), !s[..<colon].contains("/") { return false }   // user@host:repo
    return true
  }
}

// MARK: - What call sites use

/// Refused by the org policy's egress rules.
public struct EgressBlocked: Error, CustomStringConvertible, Sendable {
  public let record: EgressRecord
  public init(record: EgressRecord) { self.record = record }
  public var description: String {
    "egress blocked by the org policy: \(record.component) → \(record.destination) (\(record.channel.rawValue)): \(record.reason)"
  }
}

public enum Egress {
  /// Asks the gate in force. No policy: returns nil at once and records nothing.
  @discardableResult
  public static func check(_ channel: EgressRecord.Channel, _ destination: String, component: String) -> EgressRecord? {
    PolicyContext.gate?.check(channel: channel, destination: destination, component: component)
  }

  /// Throws `EgressBlocked` when the gate refuses.
  public static func require(_ channel: EgressRecord.Channel, _ destination: String, component: String) throws {
    if let r = check(channel, destination, component: component), r.decision == .blocked { throw EgressBlocked(record: r) }
  }

  /// The reason text when refused, else nil (for adapters that return failures instead of throwing).
  public static func refusal(_ channel: EgressRecord.Channel, _ destination: String, component: String) -> String? {
    guard let r = check(channel, destination, component: component), r.decision == .blocked else { return nil }
    return EgressBlocked(record: r).description
  }
}

/// Under a policy, a redirect is a new destination: it is checked like the first request and refused when blocked
/// (the 3xx answer is then returned as is). The gate is captured when the request starts, because delegate callbacks
/// run outside the task that made the request.
public final class EgressRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  let gate: PolicyEgressGate
  let channel: EgressRecord.Channel
  let component: String
  public init(gate: PolicyEgressGate, channel: EgressRecord.Channel, component: String) {
    self.gate = gate; self.channel = channel; self.component = component
  }
  /// nil without a policy, so requests behave exactly as before.
  public static func current(_ channel: EgressRecord.Channel, component: String) -> EgressRedirectGuard? {
    PolicyContext.gate.map { EgressRedirectGuard(gate: $0, channel: channel, component: component) }
  }
  public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                         newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    let r = gate.check(channel: channel, destination: request.url?.absoluteString ?? "", component: component + " (redirect)")
    completionHandler(r.decision == .blocked ? nil : request)
  }
}
