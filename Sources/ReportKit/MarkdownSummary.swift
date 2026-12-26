// Short Markdown for CI job summaries and PR comments.
import DesignSystem
import Foundation
import UnderstudyCore

enum MarkdownSummary {
  static func render(_ r: RunResult) -> String {
    let passed = r.scenarios.filter { $0.status == .passed }.count
    let platform = r.device.platform == .ios ? "iOS" : "Android"
    var md = "## \(inline(r.featureName.isEmpty ? r.playbookId : r.featureName)): \(r.status.rawValue)\(r.needsReview ? " (needs review)" : "")\n\n"
    md += "\(passed) of \(r.scenarios.count) scenarios passed in \(DSFormat.duration(r.durationMs)) on "
    md += "\(inline(r.device.name)) (\(platform) \(inline(r.device.osVersion))), policy \(code(r.modelPolicy)). "
    md += "Model calls: \(r.modelCalls). Memory hits: \(r.memoryHits).\n\n"

    if let b = r.blocked { md += "> **Blocked (\(b.kind.rawValue)):** \(inline(b.message)). The app was not judged.\n\n" }
    for w in r.warnings ?? [] { md += "> **Warning:** \(inline(w))\n\n" }
    if let p = r.plan, !p.items.isEmpty {
      md += "### Plan\n\n"
      for i in p.items { md += "- \(i.satisfied == true ? "✓" : i.satisfied == false ? "✗" : "·") \(inline(planLine(i)))\n" }
      md += "\n"
    }

    if !r.scenarios.isEmpty {
      md += "| Scenario | Status | Steps passed | Duration |\n|---|---|---|---|\n"
      for s in r.scenarios {
        let ok = s.steps.filter { $0.status == .passed }.count
        md += "| \(inline(s.name)) | \(s.status.rawValue) | \(ok) of \(s.steps.count) | \(DSFormat.duration(s.durationMs)) |\n"
      }
      md += "\n"
    }

    let broken = r.scenarios.compactMap { s in failingStep(s).map { (s, $0) } }
    if !broken.isEmpty {
      md += "### What went wrong\n\n"
      for (s, step) in broken {
        let kind = step.deviation == .none ? step.status.rawValue : step.deviation.rawValue
        md += "- **\(inline(s.name))**, step \(step.index) (\(kind)): \(code("\(step.keyword) \(step.text)"))"
        if let message = step.message { md += "\n  \(inline(message))" }
        md += "\n"
      }
      md += "\n"
    }

    let checks = r.allSteps.filter { !($0.toolCalls ?? []).isEmpty }
    if !checks.isEmpty {
      md += "### Backend checks\n\n"
      for step in checks {
        let last = step.toolCalls!.last!
        md += "- step \(step.index) \(step.status.rawValue): \(code(last.tool)) \(step.toolCalls!.count) call\(step.toolCalls!.count == 1 ? "" : "s")"
        md += last.ok ? "\n" : ", last: \(inline(last.error ?? last.policy ?? "failed"))\n"
      }
      md += "\n"
    }
    if let t = r.teardownCalls, !t.isEmpty {
      md += "### Teardown\n\n" + t.map { "- \(code($0.tool)) \($0.ok ? "ok" : inline($0.error ?? $0.policy ?? "failed"))\n" }.joined() + "\n"
    }

    let counts = laneCounts(r.allSteps)
    if !counts.isEmpty {
      md += "Lanes: " + counts.map { "\($0.lane.rawValue) \($0.lane.title.lowercased()) \($0.count)" }.joined(separator: ", ") + ". "
    }
    if let latency = stepLatency(r.allSteps) {
      md += "Step duration p50 \(DSFormat.duration(latency.p50)), p95 \(DSFormat.duration(latency.p95))."
    }
    return md.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
  }

  /// Text from the app under test or the playbook: no markup, no table breaks, no @mentions.
  static func inline(_ s: String) -> String {
    var out = ""
    for c in s {
      switch c {
      case "\n", "\r", "\r\n", "\t": out += " "
      case "\\", "`", "*", "_", "[", "]", "<", ">", "|", "#", "~", "&": out += "\\\(c)"
      case "@": out += "@\u{200B}"
      default: out.append(c)
      }
    }
    return out
  }

  private static func code(_ s: String) -> String {
    "`" + s.replacingOccurrences(of: "`", with: "'").replacingOccurrences(of: "\n", with: " ") + "`"
  }
}
