// `--report allure,otel` and `--otlp-endpoint <url>`, shared by `run` and `report`.
import ArgumentParser
import Engine
import Foundation
import GovernanceKit
import ReportKit
import UnderstudyCore

struct ReportOptions: ParsableArguments {
  @Option(help: ArgumentHelp("Also write these reports into the run folder: allure (allure-results/), otel (trace.otlp.json), iso29119 (iso29119.pdf: completion report and incident reports, structured after ISO/IEC/IEEE 29119-3 clauses 7.4 and 8.11). html, junit, ctrf and summary are always written.", valueName: "formats"))
  var report: String?
  @Option(name: .customLong("otlp-endpoint"), help: ArgumentHelp("Also send the trace to an OTLP/HTTP collector (POST <url>/v1/traces). Off by default; refused under policy offline, and under local unless the collector is on this Mac.", valueName: "url"))
  var otlpEndpoint: String?

  var formats: ExtraReports {
    get throws {
      var f = try report.map(ExtraReports.parse) ?? []
      if otlpEndpoint != nil { f.insert(.otel) }       // the file is what is sent, so it is kept too
      return f
    }
  }

  /// Mistakes that can be found before anything runs. `policy` is the one the run will use.
  func validate(policy: String?) throws {
    do {
      _ = try formats
      if let e = otlpEndpoint { _ = try OTelExport.check(endpoint: e, policy: policy ?? ModelPolicy.local.rawValue) }
    } catch { throw ValidationError("\(error)") }
  }

  /// Writes the extra reports of a finished run, then sends the trace if asked. Returns false if either failed.
  @discardableResult
  func render(_ r: RunResult, runDir: URL) async -> Bool {
    do {
      let f = try formats
      if !f.isEmpty {
        try ReportWriter.write(r, runDir: runDir, extra: f)
        try RunEvidence.reseal(runDir: runDir, result: r)       // the run just finished: its manifest takes the extra reports in
      }
    } catch { warn("error: cannot write the extra reports: \(error)"); return false }
    return await post(r)
  }

  /// Sends the trace when `--otlp-endpoint` was given. A collector that is down is reported, never a test failure.
  func post(_ r: RunResult) async -> Bool {
    guard let endpoint = otlpEndpoint else { return true }
    do {
      try await OTelExport.post(r, to: endpoint)
      warn("trace sent to \(endpoint)")
      return true
    } catch { warn("error: trace not sent: \(error)"); return false }
  }
}
