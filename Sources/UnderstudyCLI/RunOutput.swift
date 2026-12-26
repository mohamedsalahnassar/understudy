// What `run` prints, and in CI mode the report files next to it.
//  - default: lines for people on standard output
//  - --json:  one JSON object per line: the run events, then {"summary": …}
//  - --ci:    --json, the lines for people on standard error, and merged reports in the output folder
import Engine
import Foundation
import PlaybookKit
import UnderstudyCore
import UnderstudyMCP

final class RunOutput: RunEventSink, @unchecked Sendable {
  struct Entry: Encodable {
    var playbook: String, status: Status
    var runId: String?, runDir: String?, error: String?
    var scenariosPassed = 0, scenarios = 0, modelCalls = 0, memoryHits = 0
    var durationMs = 0.0
    var pendingReview = 0                  // steps that passed only in another way than the approved one
    var changes: [String: Int]?            // change kind -> steps
    var proposals: [Proposal]?
  }
  private struct Summary: Encodable {
    var status: Status, exitCode: Int32, runs: [Entry]
    var error: String?, output: String?, junit: String?, ctrf: String?
  }

  let json: Bool
  /// Set in CI mode: the folder for the merged reports.
  let ciFolder: URL?
  private let lock = NSLock()
  private var entries: [Entry] = [], results: [(RunResult, URL)] = [], lastError: String?

  init(json: Bool, ciFolder: URL?) {
    self.json = json || ciFolder != nil; self.ciFolder = ciFolder
    // Whoever reads the lines may go away first. The run must still end properly.
    if self.json { signal(SIGPIPE, SIG_IGN) }
  }

  /// The playbooks as they were given: with several devices they end in another order.
  var order: [String] = []

  func emit(_ e: RunEvent) { emit(e, device: nil) }
  /// `device` tells the lines of parallel runs apart.
  func emit(_ e: RunEvent, device: DeviceInfo?) {
    if case let .log(level, m) = e, level == "error" { lock.withLock { lastError = m } }
    if json {
      if let device, var o = (try? EngineJSON.encoder().encode(e)).flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] {
        o["device"] = device.id
        if let d = try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes]) { lock.withLock { say(String(decoding: d, as: UTF8.self)) } }
      } else { print(e) }
    }
    if let l = EventFormat.line(e) { text(l, device: device) }
  }
  func text(_ s: String, device: DeviceInfo?) {
    guard let device else { return text(s) }
    text(s.split(separator: "\n", omittingEmptySubsequences: true).map { "[\(device.name)] \($0)" }.joined(separator: "\n"))
  }

  /// For people.
  func text(_ s: String) { if !json { say(s) } else if ciFolder != nil { warn(s) } }

  func problem(_ message: String) { lock.withLock { lastError = message }; warn("error: \(message)") }

  /// What a person should look at after the run.
  static func lines(_ proposals: [Proposal]) -> [String] {
    guard !proposals.isEmpty else { return [] }
    var out = ["\n\(proposals.count == 1 ? "1 proposal waits" : "\(proposals.count) proposals wait") for review:"]
    for p in proposals {
      out.append("  \(p.id)  step \(p.stepIndex), \(p.kind.rawValue): \(p.summary)")
      if let b = p.before, let a = p.after, a != b { out.append("      before: \(b)\n      now:    \(a)") }
      if let e = p.playbookEdit { out.append("      playbook: \(e)") }
    }
    return out + ["  \(Brand.cliName) proposals accept <id>   or   \(Brand.cliName) proposals reject <id>"]
  }

  var pendingReview: Int { lock.withLock { entries.reduce(0) { $0 + $1.pendingReview } } }

  func begin() { lock.withLock { lastError = nil } }

  /// One playbook is done. Without a result the last error says why.
  func finished(_ playbook: String, _ result: RunResult?, runDir: String?, reason: String? = nil) {
    var e = Entry(playbook: playbook, status: result?.status ?? .error)
    if let r = result, let dir = runDir {
      e.runId = r.runId; e.runDir = dir; e.modelCalls = r.modelCalls; e.memoryHits = r.memoryHits; e.durationMs = r.durationMs
      e.scenarios = r.scenarios.count; e.scenariosPassed = r.scenarios.filter { $0.status == .passed }.count
      let steps = r.scenarios.flatMap(\.steps), kinds = steps.compactMap { $0.change?.kind.rawValue }
      e.pendingReview = steps.filter { $0.pendingReview == true }.count
      e.changes = kinds.isEmpty ? nil : Dictionary(kinds.map { ($0, 1) }, uniquingKeysWith: +)
      e.proposals = r.proposals
      for l in Self.lines(r.proposals ?? []) { text(l) }
      lock.withLock { results.append((r, URL(fileURLWithPath: dir))) }
    } else {
      e.error = reason ?? lock.withLock { lastError } ?? "the run ended without a result"
    }
    lock.withLock { entries.append(e) }
    if result == nil, let ciFolder {
      do { try lock.withLock { results.append(try CIReports.notRun(playbook, why: e.error ?? "", in: ciFolder)) } } catch { warn("error: no report for \(playbook): \(error)") }
    }
  }

  /// Returns the exit code, which turns into 2 if the reports a CI job relies on can't be written.
  func close(exitCode: Int32) -> Int32 {
    guard json else { return exitCode }
    var (entries, results, lastError) = lock.withLock { (self.entries, self.results, self.lastError) }
    func place(_ p: String) -> Int { order.firstIndex(of: p) ?? order.count }
    if !order.isEmpty {
      entries = entries.enumerated().sorted { (place($0.element.playbook), $0.offset) < (place($1.element.playbook), $1.offset) }.map(\.element)
      results = results.enumerated().sorted { (place($0.element.0.playbookPath), $0.offset) < (place($1.element.0.playbookPath), $1.offset) }.map(\.element)
    }
    var code = exitCode
    var s = Summary(status: .passed, exitCode: code, runs: entries, error: entries.compactMap(\.error).first { $0 != CIGate.sibling })
    if let ciFolder {
      do {
        try CIReports.merge(results, into: ciFolder)
        s.output = ciFolder.path
        s.junit = ciFolder.appendingPathComponent("junit.xml").path; s.ctrf = ciFolder.appendingPathComponent("ctrf.json").path
        warn("\nreports: \(ciFolder.path) (junit.xml, ctrf.json, summary.md, runs/)")
      } catch { problem("cannot write the reports: \(error)"); code = 2; s.error = "cannot write the reports: \(error)" }
    }
    if entries.isEmpty, code != 0 { s.error = s.error ?? lastError }
    s.exitCode = code; s.status = code == 0 || code == 3 ? .passed : code == 1 ? .failed : code == 4 ? .skipped : .error
    print(["summary": s])
    if let ciFolder, let d = try? EngineJSON.encoder(pretty: true).encode(s) { try? d.write(to: ciFolder.appendingPathComponent("summary.json"), options: .atomic) }
    return code
  }

  private func print<T: Encodable>(_ v: T) {
    guard let d = try? EngineJSON.encoder().encode(v) else { return }
    lock.withLock { say(String(decoding: d, as: UTF8.self)) }
  }
}

/// Checks that only CI mode makes: nobody is there to notice a warning or to answer a question.
enum CIGate {
  static let sibling = "not run, because another playbook of this job can't run"

  /// What stands in the way of a job, per playbook; nil when nothing does. One bad playbook stops the whole job.
  static func problems(_ files: [String]) -> [String: String]? {
    var out: [String: String] = [:]
    for f in files { out[f] = refusal(f) }
    return out.isEmpty ? nil : out
  }

  /// Why a playbook must not run; nil when it may.
  static func refusal(_ path: String) -> String? {
    do { _ = try RunSession.loadPlaybook(path, strict: true); return nil } catch { return "\(error)" }
  }

}

/// `<output>/runs/<run>/` holds what each run wrote; the files beside it join them.
enum CIReports {
  static func merge(_ runs: [(RunResult, URL)], into folder: URL) throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func all(_ name: String) throws -> [Data] { try runs.map { try Data(contentsOf: $0.1.appendingPathComponent(name)) } }
    try junit(all("junit.xml")).write(to: folder.appendingPathComponent("junit.xml"), options: .atomic)
    try ctrf(zip(all("ctrf.json"), runs.map { "runs/" + $0.1.lastPathComponent + "/" }).map { ($0, $1) }).write(to: folder.appendingPathComponent("ctrf.json"), options: .atomic)
    let md = try all("summary.md").map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
    try Data(md.utf8).write(to: folder.appendingPathComponent("summary.md"), options: .atomic)
  }

  static func junit(_ files: [Data]) throws -> Data {
    let root = XMLElement(name: "testsuites")
    var sums = ["tests": 0, "failures": 0, "errors": 0, "skipped": 0], time = 0.0
    for f in files {
      guard let from = try XMLDocument(data: f).rootElement() else { continue }
      func value(_ n: String) -> String { from.attribute(forName: n)?.stringValue ?? "" }
      for k in sums.keys { sums[k]! += Int(value(k)) ?? 0 }
      time += Double(value("time")) ?? 0
      for suite in from.elements(forName: "testsuite") { suite.detach(); root.addChild(suite) }
    }
    root.setAttributesWith(sums.mapValues(String.init).merging(["name": Brand.productName, "time": String(format: "%.3f", time)]) { $1 })
    let doc = XMLDocument(rootElement: root)
    doc.version = "1.0"; doc.characterEncoding = "UTF-8"
    return doc.xmlData(options: .nodePrettyPrint)
  }

  /// `prefix` leads from the merged file to the run folder, for the screenshot paths.
  static func ctrf(_ files: [(data: Data, prefix: String)]) throws -> Data {
    var merged: [String: Any] = [:], tests: [[String: Any]] = [], sums: [String: Int] = [:], start = Int.max, stop = 0
    for (data, prefix) in files {
      guard let one = try JSONSerialization.jsonObject(with: data) as? [String: Any], let r = one["results"] as? [String: Any],
            let s = r["summary"] as? [String: Any] else { throw UnderstudyError("report", "unreadable ctrf.json") }
      if merged.isEmpty { merged = one }
      for k in ["tests", "passed", "failed", "skipped", "pending", "other", "duration"] { sums[k, default: 0] += s[k] as? Int ?? 0 }
      start = min(start, s["start"] as? Int ?? start); stop = max(stop, s["stop"] as? Int ?? 0)
      for var t in r["tests"] as? [[String: Any]] ?? [] {
        if let p = t["screenshot"] as? String { t["screenshot"] = prefix + p }
        t["steps"] = (t["steps"] as? [[String: Any]])?.map { step -> [String: Any] in
          guard var extra = step["extra"] as? [String: Any], let p = extra["screenshot"] as? String else { return step }
          extra["screenshot"] = prefix + p
          return step.merging(["extra": extra]) { $1 }
        }
        tests.append(t)
      }
    }
    sums["start"] = start == .max ? 0 : start; sums["stop"] = stop
    var results = merged["results"] as? [String: Any] ?? [:]
    results["summary"] = sums; results["tests"] = tests
    // Device and run details of one run would be wrong for the others.
    if files.count > 1 { results["extra"] = nil; results["environment"] = nil }
    merged["results"] = results
    return try JSONSerialization.data(withJSONObject: merged, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
  }

  /// A playbook that never got to a device still has to show up as an error, or a job that only reads the reports looks green.
  static func notRun(_ playbook: String, why: String, in folder: URL) throws -> (RunResult, URL) {
    let meta = try? PlaybookParser.parse(fileAt: URL(fileURLWithPath: playbook))
    let name = URL(fileURLWithPath: playbook).lastPathComponent
    let id = meta.map(\.meta.id).flatMap { $0.isEmpty ? nil : $0 } ?? name
    let dir = folder.appendingPathComponent("runs").appendingPathComponent("not-run-\(safeFileName(id))-\(UUID().uuidString.prefix(8))")
    let step = StepResult(index: 1, keyword: "*", text: "start the run", line: 0, status: .error, deviation: .infrastructure, message: why)
    let scenarios = (meta?.scenarios.map(\.name)).flatMap { $0.isEmpty ? nil : $0 } ?? ["run"]
    let r = RunResult(
      runId: dir.lastPathComponent, tool: "\(Brand.productName) \(Brand.version)", playbookPath: playbook, playbookId: id,
      featureName: meta?.featureName ?? name,
      device: DeviceInfo(id: "none", name: "no device", platform: meta.map(RunSession.platform) ?? .ios, osVersion: "", state: "none"),
      modelPolicy: "none", startedAt: Date(), durationMs: 0, status: .error,
      scenarios: scenarios.map { ScenarioResult(name: $0, tags: [], status: .error, steps: [step], durationMs: 0) }, modelCalls: 0, memoryHits: 0)
    try write(String(decoding: EngineJSON.encoder(pretty: true).encode(r), as: UTF8.self), to: dir.appendingPathComponent("result.json"))
    try Factory.renderReports(runDir: dir)
    return (r, dir)
  }
}
