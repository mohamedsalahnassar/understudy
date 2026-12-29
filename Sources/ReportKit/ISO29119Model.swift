// ISO/IEC/IEEE 29119-3 style documents: the data, with no drawing. Structured after the clause headings of 7.4 (test
// completion report) and 8.11 (test incident report) that the public table-of-contents preview of edition 2021 shows.
// Only those headings are used; the clause text itself was not available, so nothing here claims conformance.
import Foundation
import UnderstudyCore

public enum ISO29119 {
  /// On every page.
  public static let footerNote = "Structured after ISO/IEC/IEEE 29119-3:2021 clauses 7.4 / 8.11; not a conformance claim"
  /// Heading names, as listed in the preview's table of contents.
  public static let completionHeadings = [
    "7.4.1 Overview", "7.4.2 Summary of testing performed", "7.4.3 Deviations from planned testing",
    "7.4.4 Test completion evaluation", "7.4.5 Factors that blocked progress", "7.4.6 Test measures", "7.4.7 Residual risks",
    "7.4.8 Test deliverables", "7.4.9 Reusable test assets", "7.4.10 Lessons learned",
  ]
  public static let incidentHeadings = [
    "8.11.1 Overview", "8.11.2 Timing information", "8.11.3 Originator", "8.11.4 Context", "8.11.5 Description of the incident",
    "8.11.6 Originator's assessment of severity", "8.11.7 Originator's assessment of priority", "8.11.8 Risk", "8.11.9 Status of the incident",
  ]
  public static let notRecorded = "Not recorded by the tool."
  public static let fileName = "iso29119.pdf"
  public static let suiteFileName = "iso29119-suite.pdf"
}

/// A run and the folder it was read from.
public struct ISO29119Run {
  public var result: RunResult
  public var dir: URL
  public init(result: RunResult, dir: URL) { self.result = result; self.dir = dir }
}

public enum IncidentSeverity: Int, Comparable, Sendable {
  case minor = 1, medium, major
  public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
  public var label: String { ["", "Minor", "Medium", "Major"][rawValue] }
}
public enum IncidentPriority: Int, Comparable, Sendable {
  case low = 1, medium, high
  public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
  public var label: String { ["", "Low", "Medium", "High"][rawValue] }
}

/// Severity and priority are derived by rule from what the run recorded. They are the tool's proposal for the
/// originator's assessment (8.11.6, 8.11.7), not a human judgement and not a business-impact rating.
public enum IncidentRules {
  /// Changes our classifier calls upkeep of the test, not a product bug.
  static let upkeep: Set<ChangeKind> = [.renamed, .moved, .insertedStep, .removedStep, .branch]

  public struct Assessment { public var severity: IncidentSeverity; public var priority: IncidentPriority; public var rationale: String }

  public static func assess(step: StepResult?, blocked: BlockedReason?) -> Assessment {
    if let b = blocked {
      switch b.kind {
      case .prerequisite, .environment:
        return .init(severity: .medium, priority: .high, rationale: "Blocked (\(b.kind.rawValue)): testing of the app did not finish, and cannot continue until this is fixed outside the app. Not an app defect.")
      case .policy:
        return .init(severity: .minor, priority: .medium, rationale: "Blocked by policy: a control stopped the run on purpose. Not an app defect.")
      }
    }
    guard let step else {
      return .init(severity: .medium, priority: .medium, rationale: "The scenario failed without a recorded failing step.")
    }
    if let kind = step.change?.kind, kind == .regression {
      return .init(severity: .major, priority: .high, rationale: "Classified as a regression: the app no longer does what the playbook expects. Failures like this are never healed.")
    }
    switch step.deviation {
    case .assertionFailed:
      return .init(severity: .major, priority: .high, rationale: "An assertion failed: the app did not do what the playbook expects. Assertion failures are never healed.")
    case .elementNotFound, .unexpectedScreen:
      if let kind = step.change?.kind, upkeep.contains(kind) {
        return .init(severity: .minor, priority: .low, rationale: "Classified as an app change (\(kind.rawValue)): likely test upkeep rather than a product bug.")
      }
      return .init(severity: .medium, priority: .medium, rationale: "The target or screen was not as expected (\(step.deviation.rawValue)), with no change classification: a product bug or a changed app cannot be told apart.")
    case .appStopped:
      return .init(severity: .major, priority: .high, rationale: "The app stopped running during the test: it crashed or was closed.")
    case .appNotInFront:
      return .init(severity: .medium, priority: .medium, rationale: "The app was running, but something else was on screen; whether the app gave way on purpose is not established.")
    case .actionFailed, .timeout:
      return .init(severity: .medium, priority: .medium, rationale: "The step could not be carried out (\(step.deviation.rawValue)); whether the app or the environment is at fault is not established.")
    case .infrastructure:
      return .init(severity: .minor, priority: .medium, rationale: "Device, model or permission problem, not the app. It stopped testing, so it is worth fixing.")
    case .none:
      return .init(severity: .medium, priority: .medium, rationale: "The step ended in error with no deviation kind recorded.")
    }
  }
}

public struct Incident {
  public var id: String
  public var run: RunResult
  public var runDir: URL
  public var failing: [(scenario: ScenarioResult, step: StepResult?)]
  public var blocked: BlockedReason?
  public var assessment: IncidentRules.Assessment

  public var primary: (scenario: ScenarioResult, step: StepResult?)? { failing.first }
  public var title: String {
    if let b = blocked { return "Run blocked (\(b.kind.rawValue)): \(b.message)" }
    if let (s, step) = primary { return step.map { "Step \($0.index) \($0.status == .error ? "errored" : "failed") in \"\(s.name)\"" } ?? "Scenario \"\(s.name)\" failed" }
    return "Run \(run.status.rawValue)"
  }
}

public enum ISO29119Builder {
  /// A run is an incident when its status is failed or error, or when it was blocked. One incident per run (per playbook run).
  public static func isIncident(_ r: RunResult) -> Bool { r.status == .failed || r.status == .error || r.blocked != nil }

  public static func incidents(_ runs: [ISO29119Run]) -> [Incident] {
    var out: [Incident] = []
    for run in runs where isIncident(run.result) {
      let r = run.result
      let failing = r.scenarios.filter { $0.status == .failed || $0.status == .error }.map { (scenario: $0, step: failingStep($0)) }
      let assessments = failing.map { IncidentRules.assess(step: $0.step, blocked: nil) }
      var a = r.blocked.map { IncidentRules.assess(step: nil, blocked: $0) }
        ?? assessments.max { ($0.severity, $0.priority) < ($1.severity, $1.priority) }
        ?? IncidentRules.assess(step: nil, blocked: nil)
      if r.blocked == nil, failing.count > 1 { a.rationale += " Highest of \(failing.count) failing scenarios." }
      out.append(Incident(id: String(format: "IR-%03d", out.count + 1), run: r, runDir: run.dir, failing: failing, blocked: r.blocked, assessment: a))
    }
    return out
  }
}

// MARK: - Manifest on the cover page

/// The run's manifest as the cover page shows it (read only; `ManifestVerifier` does the checking).
public enum ManifestStatus: Equatable {
  case none
  case unreadable(String)
  case unsigned(runId: String, files: String)
  case signedVerified(runId: String, keyId: String, files: String)
  case signedNotVerified(runId: String, keyId: String, why: String, files: String)

  public var runId: String? {
    switch self {
    case .unsigned(let r, _), .signedVerified(let r, _, _), .signedNotVerified(let r, _, _, _): return r
    default: return nil
    }
  }
}
