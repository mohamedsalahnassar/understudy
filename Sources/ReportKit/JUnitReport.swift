// JUnit XML: one testsuite per playbook, one testcase per scenario.
import Foundation
import UnderstudyCore

enum JUnitReport {
  static func render(_ r: RunResult) -> String {
    var failures = r.scenarios.filter { $0.status == .failed }.count
    var errors = r.scenarios.filter { $0.status == .error }.count
    let skipped = r.scenarios.filter { $0.status == .skipped }.count
    var tests = r.scenarios.count
    // A run that died before any scenario must not look green (or empty) in CI.
    let runLevelProblem = (r.status == .failed || r.status == .error) && failures == 0 && errors == 0
    if runLevelProblem {
      tests += 1
      if r.status == .failed { failures += 1 } else { errors += 1 }
    }

    let counts = "tests=\"\(tests)\" failures=\"\(failures)\" errors=\"\(errors)\" skipped=\"\(skipped)\""
    let suite = escapeMarkup(r.featureName.isEmpty ? r.playbookId : r.featureName)
    var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    xml += "<testsuites name=\"\(escapeMarkup(r.toolNameAndVersion.name))\" \(counts) time=\"\(seconds(r.durationMs))\">\n"
    xml += "  <testsuite name=\"\(suite)\" \(counts) time=\"\(seconds(r.durationMs))\" timestamp=\"\(iso8601(r.startedAt))\">\n"
    xml += "    <properties>\n"
    var properties: [(String, String)] = [
      ("runId", r.runId), ("playbookId", r.playbookId), ("device", r.device.name),
      ("platform", "\(r.device.platform.rawValue) \(r.device.osVersion)"), ("modelPolicy", r.modelPolicy),
      ("modelCalls", "\(r.modelCalls)"), ("memoryHits", "\(r.memoryHits)"),
    ]
    properties += (r.warnings ?? []).map { ("warning", $0) }
    if let b = r.blocked { properties.append(("blocked", "\(b.kind.rawValue): \(b.message)")) }
    properties += (r.plan?.items ?? []).map { ("plan", planLine($0)) }
    properties += r.reportableEnvironment.map { ("env.\($0.key)", $0.value) }
    for (name, value) in properties {
      xml += "      <property name=\"\(escapeMarkup(name))\" value=\"\(escapeMarkup(value))\"/>\n"
    }
    xml += "    </properties>\n"

    for s in r.scenarios {
      xml += "    <testcase name=\"\(escapeMarkup(s.name))\" classname=\"\(escapeMarkup(r.playbookId))\" "
      xml += "file=\"\(escapeMarkup(r.playbookPath))\" time=\"\(seconds(s.durationMs))\">\n"
      switch s.status {
      case .failed, .error:
        let tag = s.status == .failed ? "failure" : "error"
        let step = failingStep(s)
        let message = step.map(failureMessage) ?? "Scenario \(s.status.rawValue)"
        let type = step.map { $0.deviation == .none ? s.status.rawValue : $0.deviation.rawValue } ?? s.status.rawValue
        xml += "      <\(tag) message=\"\(escapeMarkup(message))\" type=\"\(escapeMarkup(type))\">"
        xml += "\(escapeMarkup(message))</\(tag)>\n"
      case .skipped:
        if let b = r.blocked { xml += "      <skipped message=\"\(escapeMarkup("blocked: \(b.message)"))\"/>\n" } else { xml += "      <skipped/>\n" }
      case .passed:
        break
      }
      xml += "      <system-out>\(escapeMarkup(stepLog(s)))</system-out>\n"
      xml += "    </testcase>\n"
    }
    if runLevelProblem {
      let tag = r.status == .failed ? "failure" : "error"
      xml += "    <testcase name=\"run\" classname=\"\(escapeMarkup(r.playbookId))\" time=\"\(seconds(r.durationMs))\">\n"
      xml += "      <\(tag) message=\"The run ended with status \(r.status.rawValue) without a failing scenario\" type=\"\(r.status.rawValue)\"/>\n"
      xml += "    </testcase>\n"
    }
    xml += "  </testsuite>\n</testsuites>\n"
    return xml
  }

  private static func seconds(_ ms: Double) -> String {
    String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), ms.isFinite ? ms / 1000 : 0)
  }
}
