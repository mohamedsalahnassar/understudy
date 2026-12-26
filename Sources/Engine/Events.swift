// Event sinks: JSON lines on disk, console lines, and fan-out.
import Foundation
import UnderstudyCore

/// Appends one JSON object per line. Each line is handed to the kernel in a single write, so a tailing reader sees it at once.
public final class FileEventSink: RunEventSink, @unchecked Sendable {
  private let lock = NSLock()
  private let handle: FileHandle
  private let encoder = EngineJSON.encoder()
  public init(url: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
    handle = try FileHandle(forWritingTo: url)
    try handle.seekToEnd()
  }
  deinit { try? handle.close() }
  public func emit(_ event: RunEvent) {
    lock.withLock {
      guard var d = try? encoder.encode(event) else { return }
      d.append(0x0A)
      try? handle.write(contentsOf: d)
    }
  }
}

public struct ConsoleEventSink: RunEventSink {
  let write: @Sendable (String) -> Void
  public init(write: @escaping @Sendable (String) -> Void = { print($0); fflush(stdout) }) { self.write = write }
  public func emit(_ event: RunEvent) { if let l = EventFormat.line(event) { write(l) } }
}

public struct MultiEventSink: RunEventSink {
  let sinks: [RunEventSink]
  public init(_ sinks: [RunEventSink?]) { self.sinks = sinks.compactMap { $0 } }
  public func emit(_ event: RunEvent) { sinks.forEach { $0.emit(event) } }
}

/// One human-readable line per event, shared by the CLI and in-process runs.
public enum EventFormat {
  public static func line(_ event: RunEvent) -> String? {
    switch event {
    case let .runStarted(runId, _, device): return "Run \(runId) on \(device.name) (\(device.platform.rawValue) \(device.osVersion))"
    case let .plan(p): return plan(p)
    case let .scenarioStarted(name): return "\nScenario: \(name)"
    case .stepStarted: return nil
    case let .stepFinished(s): return step(s)
    case .scenarioFinished: return nil
    case let .log(level, message): return level == "debug" ? nil : "  [\(level)] \(message)"
    case .runFinished: return nil
    }
  }
  /// "Plan:" and one line per `requires` predicate. Before the plan has run, items have no mark yet.
  public static func plan(_ p: RunPlan) -> String? {
    guard !p.items.isEmpty else { return nil }
    var lines = ["Plan:"]
    for i in p.items {
      let mark = i.satisfied.map { $0 ? "✓" : "✗" } ?? "·"
      var l = "  \(mark) \(i.predicate.raw)  ← \(i.strategy.rawValue): \(i.detail)"
      if let ms = i.durationMs { l += "  \(Int(ms.rounded())) ms" }
      if let e = i.error { l += "\n        \(e)" }
      lines.append(l)
    }
    return lines.joined(separator: "\n")
  }

  public static func step(_ s: StepResult) -> String {
    let mark: String
    switch s.status { case .passed: mark = "✓"; case .failed: mark = "✗"; case .skipped: mark = "-"; case .error: mark = "!" }
    let lane = (s.lane?.rawValue ?? "").padding(toLength: 4, withPad: " ", startingAt: 0)
    var l = "\(mark) \(String(format: "%02d", s.index)) \(lane) \(s.keyword) \(s.text)"
    if s.status != .skipped { l += "  \(Int(s.durationMs.rounded())) ms" }
    if s.status == .failed || s.status == .error {
      l += "\n        \(s.deviation.rawValue): \(s.message ?? "no details")"
    }
    if let c = s.change {
      l += "\n        \(s.pendingReview == true ? "worked another way, pending review; " : "")app change: \(c.kind.rawValue) (\(c.reason); \(c.classifier))"
    }
    return l
  }
}

/// Incremental reader for a file that another process is appending JSON lines to.
public final class EventTail {
  private let url: URL
  private var offset: UInt64 = 0
  private var pending = Data()
  public init(url: URL) { self.url = url }
  public func poll() -> [RunEvent] {
    guard let h = try? FileHandle(forReadingFrom: url) else { return [] }
    defer { try? h.close() }
    guard (try? h.seek(toOffset: offset)) != nil, let d = try? h.readToEnd(), !d.isEmpty else { return [] }
    offset += UInt64(d.count)
    pending.append(d)
    var out: [RunEvent] = []
    while let nl = pending.firstIndex(of: 0x0A) {
      let line = pending[pending.startIndex..<nl]
      if let e = try? EngineJSON.decoder().decode(RunEvent.self, from: Data(line)) { out.append(e) }
      pending = Data(pending[pending.index(after: nl)...])
    }
    return out
  }
}
