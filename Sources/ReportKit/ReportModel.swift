// Numbers and text helpers shared by every report format, so they can't disagree.
import DesignSystem
import Foundation
import UnderstudyCore

/// Environment keys that are never written to any report.
let redactedKeyFragments = ["secret", "token", "password"]

extension RunResult {
  var reportableEnvironment: [(key: String, value: String)] {
    environment
      .filter { entry in
        let key = entry.key.lowercased()
        return !redactedKeyFragments.contains { key.contains($0) }
      }
      .sorted { $0.key < $1.key }
      .map { (key: $0.key, value: $0.value) }
  }

  var allSteps: [StepResult] { scenarios.flatMap(\.steps) }

  /// `tool` is "<product name> <version>".
  var toolNameAndVersion: (name: String, version: String?) {
    let parts = tool.split(separator: " ")
    guard parts.count > 1, let last = parts.last, last.first?.isNumber == true else {
      return (tool.isEmpty ? Brand.productName : tool, nil)
    }
    return (parts.dropLast().joined(separator: " "), String(last))
  }
}

/// Model invocations in a step; heuristic and memory lanes are not model calls.
func modelCalls(in steps: [StepResult]) -> Int {
  steps.reduce(0) { total, step in
    total + step.models.filter { $0.lane != .memory && $0.lane != .heuristic }.count
  }
}

/// Steps per lane, in lane order, skipping lanes that were not used. Skipped steps have no lane.
func laneCounts(_ steps: [StepResult]) -> [(lane: DSLane, count: Int)] {
  DSLane.allCases.compactMap { lane in
    let n = steps.filter { $0.status != .skipped && $0.lane?.rawValue == lane.rawValue }.count
    return n == 0 ? nil : (lane: lane, count: n)
  }
}

/// Nearest-rank percentile; nil for no samples.
func percentile(_ values: [Double], _ p: Double) -> Double? {
  guard !values.isEmpty else { return nil }
  let sorted = values.sorted()
  let rank = Int((p / 100 * Double(sorted.count)).rounded(.up))
  return sorted[min(max(rank, 1), sorted.count) - 1]
}

struct LatencySummary {
  let samples: Int
  let p50: Double, p95: Double, max: Double

  init?(_ values: [Double]) {
    guard let p50 = percentile(values, 50), let p95 = percentile(values, 95), let max = values.max() else { return nil }
    self.samples = values.count
    self.p50 = p50
    self.p95 = p95
    self.max = max
  }
}

func stepLatency(_ steps: [StepResult]) -> LatencySummary? {
  LatencySummary(steps.filter { $0.status != .skipped }.map(\.durationMs))
}

func settleLatency(_ steps: [StepResult]) -> LatencySummary? {
  LatencySummary(steps.compactMap(\.settleMs))
}

/// The first failed or errored step of a scenario.
func failingStep(_ s: ScenarioResult) -> StepResult? {
  s.steps.first { $0.status == .failed || $0.status == .error }
}

func failureMessage(_ step: StepResult) -> String {
  "Step \(step.index) \(step.status == .error ? "errored" : "failed"): \(step.keyword) \(step.text)"
    + (step.message.map { " (\($0))" } ?? "")
}

/// Plain-text log of a scenario, one line per step.
func stepLog(_ s: ScenarioResult) -> String {
  s.steps.map { step in
    var line = "\(step.status.rawValue.uppercased().padding(toLength: 7, withPad: " ", startingAt: 0)) "
      + "\(step.index). \(step.keyword) \(step.text)"
    var facts: [String] = []
    if let lane = step.lane { facts.append(lane.rawValue) }
    if step.status != .skipped { facts.append(DSFormat.duration(step.durationMs)) }
    if let by = step.resolvedBy { facts.append(by) }
    if !facts.isEmpty { line += "  [\(facts.joined(separator: ", "))]" }
    if step.deviation != .none { line += "\n        \(step.deviation.rawValue): \(step.message ?? "no detail")" }
    else if let message = step.message { line += "\n        \(message)" }
    return line
  }.joined(separator: "\n")
}

func iso8601(_ date: Date) -> String {
  let f = ISO8601DateFormatter()
  f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  return f.string(from: date)
}

/// Drops characters XML 1.0 forbids (most control characters), then escapes markup.
/// Also used for HTML: the five entities are valid in both.
func escapeMarkup(_ s: String) -> String {
  var out = ""
  out.reserveCapacity(s.utf8.count)
  for u in s.unicodeScalars {
    switch u {
    case "&": out += "&amp;"
    case "<": out += "&lt;"
    case ">": out += "&gt;"
    case "\"": out += "&quot;"
    case "'": out += "&#39;"
    case "\t", "\n", "\r": out.unicodeScalars.append(u)
    default:
      if u.value < 0x20 || u.value == 0xFFFE || u.value == 0xFFFF { continue }
      out.unicodeScalars.append(u)
    }
  }
  return out
}

/// The screenshot path as a path inside `runDir`, or nil if it points anywhere else.
func relativeArtifactPath(_ path: String?, runDir: URL) -> String? {
  guard var p = path, !p.isEmpty else { return nil }
  if p.hasPrefix("/") {
    let base = runDir.standardizedFileURL.path + "/"
    let full = URL(fileURLWithPath: p).standardizedFileURL.path
    guard full.hasPrefix(base) else { return nil }
    p = String(full.dropFirst(base.count))
  }
  if p.split(separator: "/").contains("..") { return nil }
  return p
}

/// Percent-encodes a relative path for use in href / src (a ":" can't be read as a URL scheme).
func urlPath(_ p: String) -> String {
  var allowed = CharacterSet.alphanumerics
  allowed.insert(charactersIn: "-._~/")
  return p.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
}

extension RunResult {
  /// Some step worked only by acting differently from what is approved.
  var needsReview: Bool { scenarios.contains { $0.steps.contains { $0.pendingReview == true } } }
}


/// One line per plan item: "user.logged_in(role=retail) ← tool: shop-api.create_test_user(…) (ok)".
func planLine(_ i: PlanItem) -> String {
  var l = "\(i.predicate.raw) ← \(i.strategy.rawValue): \(i.detail)"
  if let e = i.error, !i.detail.contains(e) { l += " (\(e))" }
  return l
}
