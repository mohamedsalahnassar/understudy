// Shared memory: decision memory and the App Map as one small JSON file per entry, so two people's exports merge with plain git.
//
// What is shared: remembered steps (decision memory) and the screens and moves of the App Map. What is not: proposals (a review
// is one person's decision; `review export` turns accepted ones into a branch), screenshots, hit counters, strikes, stale marks,
// the screen sketches that explain a change, the local listing order, run folders. Typed text, captured values, session tokens and whatever a
// `secret://` reference resolved to are never written (see `ShareScrubber`).
import CryptoKit
import Foundation
import ToolKit
import UnderstudyCore

/// One remembered step, as it goes into a shared folder. No timestamp except `lastSeen` at day granularity.
public struct SharedMemoryEntry: Codable, Equatable, Sendable {
  public var format: Int
  public var playbookId: String
  public var platform: Platform
  public var scenario: String
  public var keyword: StepKeyword
  public var step: String
  public var signature: String
  public var actions: [StoredAction]?
  public var assertion: Assertion?
  public var learnedFrom: Lane
  public var screenId: String?
  public var lastSeen: String            // yyyy-MM-dd (UTC)

  var key: MemoryKey { MemoryKey(playbookId: playbookId, platform: platform, scenario: scenario, keyword: keyword, step: step, signature: signature) }
}

public struct SharedScreen: Codable, Equatable, Sendable {
  public var format: Int
  public var id: String
  public var name: String
  public var landmarks: [String]
  public var lastSeen: String
}

public struct SharedEdge: Codable, Equatable, Sendable {
  public var format: Int
  public var from: String
  public var to: String
  public var action: PlannedAction
  public var label: String
  public var lastSeen: String
  var fileId: String {
    let a = String(decoding: (try? EngineJSON.encoder().encode(action)) ?? Data(), as: UTF8.self)
    return Self.hash([from, to, a])
  }
  static func hash(_ parts: [String]) -> String {
    SHA256.hash(data: Data(parts.map { "\($0.utf8.count):\($0)" }.joined().utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
  }
}

/// Keeps secrets and typed text out of anything that is shared. Every exported string passes through here, and the written
/// files are checked once more against the registered values before they are accepted.
public struct ShareScrubber: Sendable {
  public static let placeholder = "[redacted]"
  private let redactor = SecretRedactor()
  private let values: [String]

  /// `secretValues`: values to remove wherever they occur (also JSON-escaped, URL-encoded and base64). `environment`: variables
  /// whose names say they hold a secret are registered too, so `secret://env/NAME` values never need to be listed by hand.
  public init(secretValues: [String] = [], environment: [String: String] = ProcessInfo.processInfo.environment) {
    var all = secretValues.filter { $0.count >= 3 }
    for (name, value) in environment.sorted(by: { $0.key < $1.key })
    where value.count >= 6 && name.range(of: #"(?i)(token|password|passwd|secret|api[_-]?key|credential|private[_-]?key)"#, options: .regularExpression) != nil {
      all.append(value)
    }
    for v in all { redactor.register(value: v, reference: Self.placeholder) }
    values = all
  }

  private static let patterns: [(NSRegularExpression, String)] = [
    (#"(?i)([?&#;](?:access_token|id_token|refresh_token|token|session(?:_?id)?|sid|auth(?:orization)?|api[_-]?key|apikey|key|password|passwd|pwd|secret|code|jwt|otp|signature|sig)=)[^&\s"'#]*"#, "$1\(placeholder)"),
    (#"\beyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]*"#, placeholder),
    (#"(?i)\bBearer\s+[A-Za-z0-9._~+/=-]{8,}"#, "Bearer \(placeholder)"),
    (#"://[^/\s:@"']+:[^/\s@"']+@"#, "://\(placeholder)@"),
    (#"(?<![A-Za-z0-9_-])[A-Za-z0-9_-]{32,}(?![A-Za-z0-9_-])"#, placeholder),
  ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

  public func clean(_ text: String) -> String {
    var out = redactor.redact(text)
    for (re, template) in Self.patterns {
      out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: template)
    }
    return out
  }

  /// True if `text` holds a registered secret value in any form. Used as the last check on what is about to be written.
  public func leaks(_ text: String) -> Bool { redactor.redact(text) != text }

  /// Typed text is shared only as references to data (`${name}`): a value typed into a field may be a person's own.
  static func isPlaceholderOnly(_ text: String) -> Bool {
    text.range(of: #"^(\$\{[A-Za-z_][A-Za-z0-9_]*\})+$"#, options: .regularExpression) != nil
  }
  static func carriesTypedText(_ actions: [StoredAction]?) -> Bool {
    (actions ?? []).contains { a in
      a.kind == .type && a.text.map { !isPlaceholderOnly($0) } == true
    }
  }

  func clean(_ a: StoredAction) -> StoredAction {
    var a = a
    a.text = a.text.map { clean($0) }
    if var l = a.locator {
      l.identifier = l.identifier.map { clean($0) }; l.label = l.label.map { clean($0) }   // `context` is a digest
      a.locator = l
    }
    return a
  }
  func clean(_ a: Assertion) -> Assertion {
    Assertion(kind: a.kind, target: a.target.map(clean), expected: a.expected.map(clean), statement: clean(a.statement))
  }
}

public enum MemorySync {
  public static let formatVersion = 1

  public struct ExportReport: Equatable, Sendable {
    public var written = 0
    public var unchanged = 0
    public var keptNewer = 0              // a file in the folder is from a later day than the local entry
    public var skippedTypedText = 0       // the step typed something other than data placeholders
    public var skippedUnsafe = 0          // masking would have changed the key of the entry
    public var skippedUnproven = 0        // retired or stale: it has to prove itself again before it is worth sharing
    public var masked = 0                 // entries shared with some text masked
    public var screens = 0
    public var edges = 0
  }
  public struct ImportReport: Equatable, Sendable {
    public var added = 0
    public var replaced = 0
    public var kept = 0                   // local one stays: newer, or the same day
    public var invalid: [String] = []     // files that were not read, with why
    public var screens = 0
    public var edges = 0
  }

  // MARK: Day granularity and the merge rule

  static func day(_ d: Date) -> String {
    let c = Calendar(identifier: .gregorian)
    var utc = c; utc.timeZone = TimeZone(identifier: "UTC")!
    let p = utc.dateComponents([.year, .month, .day], from: d)
    return String(format: "%04d-%02d-%02d", p.year ?? 1970, p.month ?? 1, p.day ?? 1)
  }
  static func date(day: String) -> Date? {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian); f.timeZone = TimeZone(identifier: "UTC"); f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f.date(from: day)
  }

  /// The merge rule for two entries with the same key: the one seen on the later day wins, a tie keeps the local one.
  /// Days are `yyyy-MM-dd`, so they compare as strings.
  public static func incomingWins(localSeen: String, incomingSeen: String) -> Bool { incomingSeen > localSeen }

  // MARK: Layout

  static func playbookFolder(_ id: String) -> String { safeFileName(id) }
  static func appFolder(_ appId: String, _ platform: Platform) -> String { "\(safeFileName(appId))-\(platform.rawValue)" }

  private static func write(_ value: some Encodable, to url: URL, lastSeen: String, report: inout ExportReport, local: (Data) -> String?) throws {
    var data = try EngineJSON.encoder(pretty: true).encode(value)
    data.append(0x0A)
    if let old = try? Data(contentsOf: url) {
      if old == data { report.unchanged += 1; return }
      if let seen = local(old), seen > lastSeen { report.keptNewer += 1; return }
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
    report.written += 1
  }

  // MARK: Export

  /// `workDir` is `<project>/.understudy`. Writes into `dir`; never deletes what is already there.
  @discardableResult
  public static func export(workDir: URL, to dir: URL, scrubber: ShareScrubber = ShareScrubber()) throws -> ExportReport {
    var report = ExportReport()
    var written: [URL] = []
    func put(_ value: some Encodable, _ url: URL, seen: String) throws {
      let before = report.written
      try write(value, to: url, lastSeen: seen, report: &report) { data in
        (try? EngineJSON.decoder().decode(LastSeenOnly.self, from: data))?.lastSeen
      }
      if report.written > before { written.append(url) }
    }

    let memoryRoot = workDir.appendingPathComponent("memory")
    let files = ((try? FileManager.default.contentsOfDirectory(at: memoryRoot, includingPropertiesForKeys: nil)) ?? [])
      .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    for f in files {
      guard let d = try? Data(contentsOf: f), let header = try? EngineJSON.decoder().decode(MemoryFileHeader.self, from: d) else { continue }
      let memory = DecisionMemory(root: memoryRoot, playbookId: header.playbookId)
      for (id, e) in memory.identified.sorted(by: { $0.id < $1.id }) {
        if e.isRetired || e.stale != nil { report.skippedUnproven += 1; continue }
        if ShareScrubber.carriesTypedText(e.actions) { report.skippedTypedText += 1; continue }
        let key = MemoryKey(playbookId: header.playbookId, platform: e.platform, scenario: e.scenario, keyword: e.keyword, step: e.step, signature: e.signature)
        // What the entry is found by must survive unchanged, or the file would be a different entry than the one it is named for.
        guard scrubber.clean(e.scenario) == e.scenario, scrubber.clean(e.step) == e.step,
              scrubber.clean(e.signature) == e.signature, key.id == id else { report.skippedUnsafe += 1; continue }
        let actions = e.actions?.map(scrubber.clean), assertion = e.assertion.map(scrubber.clean)
        if actions != e.actions || assertion != e.assertion { report.masked += 1 }
        let seen = day(e.lastHitAt ?? e.createdAt)
        let shared = SharedMemoryEntry(format: formatVersion, playbookId: header.playbookId, platform: e.platform, scenario: e.scenario,
                                       keyword: e.keyword, step: e.step, signature: e.signature, actions: actions, assertion: assertion,
                                       learnedFrom: e.learnedFrom, screenId: e.screenId, lastSeen: seen)
        try put(shared, dir.appendingPathComponent("memory").appendingPathComponent(playbookFolder(header.playbookId))
          .appendingPathComponent(id + ".json"), seen: seen)
      }
    }

    for map in AppMapStore.maps(root: workDir) {
      let base = dir.appendingPathComponent("appmap").appendingPathComponent(appFolder(map.appId, map.platform))
      for s in map.screens.sorted(by: { $0.id < $1.id }) {
        let seen = day(s.lastSeen)
        let shared = SharedScreen(format: formatVersion, id: s.id, name: scrubber.clean(s.name), landmarks: s.landmarks.map(scrubber.clean), lastSeen: seen)
        try put(shared, base.appendingPathComponent("screens").appendingPathComponent(safeFileName(s.id) + ".json"), seen: seen)
        report.screens += 1
      }
      for e in map.edges {
        var a = e.action
        a.ref = nil; a.text = nil                       // typed text has no place in a shared map
        a.identifier = a.identifier.map(scrubber.clean); a.label = a.label.map(scrubber.clean)
        let seen = day(e.lastSeen)
        let shared = SharedEdge(format: formatVersion, from: e.from, to: e.to, action: a, label: scrubber.clean(e.label), lastSeen: seen)
        try put(shared, base.appendingPathComponent("edges").appendingPathComponent(shared.fileId + ".json"), seen: seen)
        report.edges += 1
      }
    }

    // Last line of defence: nothing that was just written may hold a secret value.
    for u in written {
      if let text = try? String(contentsOf: u, encoding: .utf8), scrubber.leaks(text) {
        try? FileManager.default.removeItem(at: u)
        throw UnderstudyError("memory.leak", "refusing to export: \(u.lastPathComponent) would hold a secret value; it was removed")
      }
    }
    return report
  }

  private struct LastSeenOnly: Decodable { var lastSeen: String }
  private struct MemoryFileHeader: Decodable { var playbookId: String }

  // MARK: Import

  /// Merges a shared folder into the local memory and App Map. An entry with the same key is replaced only by one from a later
  /// day (`incomingWins`); anything else stays. Files that don't check out are skipped and named in the report.
  @discardableResult
  public static func importShared(from dir: URL, workDir: URL) throws -> ImportReport {
    var report = ImportReport()
    let fm = FileManager.default
    func files(_ sub: URL) -> [URL] {
      ((try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: nil)) ?? [])
        .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    func folders(_ sub: URL) -> [URL] {
      ((try? fm.contentsOfDirectory(at: sub, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
        .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
    let memoryRoot = workDir.appendingPathComponent("memory")
    for folder in folders(dir.appendingPathComponent("memory")) {
      var perPlaybook: [String: [(id: String, entry: MemoryEntry)]] = [:]
      for f in files(folder) {
        let name = f.lastPathComponent
        guard let d = try? Data(contentsOf: f), let s = try? EngineJSON.decoder().decode(SharedMemoryEntry.self, from: d) else {
          report.invalid.append("\(folder.lastPathComponent)/\(name): not a shared memory entry"); continue
        }
        guard s.format == formatVersion else { report.invalid.append("\(folder.lastPathComponent)/\(name): format \(s.format) is not supported"); continue }
        guard s.key.id + ".json" == name, playbookFolder(s.playbookId) == folder.lastPathComponent else {
          report.invalid.append("\(folder.lastPathComponent)/\(name): the name does not match what the file says"); continue
        }
        guard let seen = date(day: s.lastSeen) else { report.invalid.append("\(folder.lastPathComponent)/\(name): bad lastSeen"); continue }
        guard !ShareScrubber.carriesTypedText(s.actions) else { report.invalid.append("\(folder.lastPathComponent)/\(name): carries typed text"); continue }
        guard s.actions != nil || s.assertion != nil else { report.invalid.append("\(folder.lastPathComponent)/\(name): holds nothing to replay"); continue }
        let e = MemoryEntry(platform: s.platform, scenario: s.scenario, keyword: s.keyword, step: s.step, signature: s.signature,
                            actions: s.actions, assertion: s.assertion, learnedFrom: s.learnedFrom, hits: 0, strikes: 0, order: 0,
                            createdAt: seen, lastHitAt: seen, seen: nil, screenId: s.screenId)
        perPlaybook[s.playbookId, default: []].append((s.key.id, e))
      }
      for (playbookId, entries) in perPlaybook.sorted(by: { $0.key < $1.key }) {
        let m = DecisionMemory(root: memoryRoot, playbookId: playbookId)
        let r = try m.adopt(entries) { local, incoming in
          incomingWins(localSeen: day(local.lastHitAt ?? local.createdAt), incomingSeen: day(incoming.lastHitAt ?? incoming.createdAt))
        }
        report.added += r.added; report.replaced += r.replaced; report.kept += entries.count - r.added - r.replaced
      }
    }

    for folder in folders(dir.appendingPathComponent("appmap")) {
      var screens: [SharedScreen] = [], edges: [SharedEdge] = []
      for f in files(folder.appendingPathComponent("screens")) {
        if let d = try? Data(contentsOf: f), let s = try? EngineJSON.decoder().decode(SharedScreen.self, from: d), s.format == formatVersion,
           date(day: s.lastSeen) != nil { screens.append(s) } else { report.invalid.append("\(folder.lastPathComponent)/screens/\(f.lastPathComponent)") }
      }
      for f in files(folder.appendingPathComponent("edges")) {
        if let d = try? Data(contentsOf: f), let e = try? EngineJSON.decoder().decode(SharedEdge.self, from: d), e.format == formatVersion,
           date(day: e.lastSeen) != nil, e.action.text == nil { edges.append(e) } else { report.invalid.append("\(folder.lastPathComponent)/edges/\(f.lastPathComponent)") }
      }
      guard !screens.isEmpty || !edges.isEmpty else { continue }
      let (appId, platform) = try appIdentity(folder.lastPathComponent, in: dir)
      let url = AppMapStore.url(root: workDir, appId: appId, platform: platform)
      var map = (try? Data(contentsOf: url)).flatMap { try? EngineJSON.decoder().decode(AppMap.self, from: $0) } ?? AppMap(appId: appId, platform: platform)
      var changed = false
      for s in screens {
        let seen = date(day: s.lastSeen)!
        if let i = map.screens.firstIndex(where: { $0.id == s.id }) {
          guard incomingWins(localSeen: day(map.screens[i].lastSeen), incomingSeen: s.lastSeen) else { continue }
          map.screens[i].name = s.name; map.screens[i].landmarks = s.landmarks; map.screens[i].lastSeen = seen
        } else {
          var name = s.name, n = 2
          while map.screens.contains(where: { $0.name == name }) { name = "\(s.name) (\(n))"; n += 1 }
          map.screens.append(AppMapScreen(id: s.id, name: name, landmarks: s.landmarks, visits: 1, lastSeen: seen))
        }
        changed = true; report.screens += 1
      }
      for e in edges {
        let seen = date(day: e.lastSeen)!
        if let i = map.edges.firstIndex(where: { $0.from == e.from && $0.to == e.to && $0.action == e.action }) {
          guard incomingWins(localSeen: day(map.edges[i].lastSeen), incomingSeen: e.lastSeen) else { continue }
          map.edges[i].label = e.label; map.edges[i].lastSeen = seen
        } else {
          map.edges.append(AppMapEdge(from: e.from, to: e.to, action: e.action, label: e.label, count: 1, lastSeen: seen))
        }
        changed = true; report.edges += 1
      }
      if changed {
        map.screens.sort { $0.id < $1.id }
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try EngineJSON.encoder(pretty: true).encode(map).write(to: url, options: .atomic)
      }
    }
    return report
  }

  /// The folder name is `<app>-<platform>` (the app id as `safeFileName` leaves it).
  private static func appIdentity(_ folder: String, in dir: URL) throws -> (String, Platform) {
    for p in [Platform.ios, .android] where folder.hasSuffix("-\(p.rawValue)") {
      return (String(folder.dropLast(p.rawValue.count + 1)), p)
    }
    throw UnderstudyError("memory.import", "cannot tell the platform of appmap/\(folder)")
  }
}
