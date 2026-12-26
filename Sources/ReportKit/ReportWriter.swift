// ReportKit: RunResult -> report.html, junit.xml, ctrf.json, summary.md (always), allure-results/ and trace.otlp.json (on request).
import Foundation
import GovernanceKit
import UnderstudyCore

/// Report formats beyond the four that every run writes. `--report allure,otel`.
public struct ExtraReports: OptionSet, Sendable {
  public let rawValue: Int
  public init(rawValue: Int) { self.rawValue = rawValue }
  public static let allure = ExtraReports(rawValue: 1)
  public static let otel = ExtraReports(rawValue: 2)
  public static let iso29119 = ExtraReports(rawValue: 4)

  /// "allure,otel"; html, junit, ctrf and summary are accepted (they are always written). Anything else is an error.
  public static func parse(_ list: String) throws -> ExtraReports {
    var out: ExtraReports = []
    for raw in list.split(separator: ",") {
      switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
      case "allure": out.insert(.allure)
      case "otel", "otlp": out.insert(.otel)
      case "iso29119", "iso-29119", "29119": out.insert(.iso29119)
      case "html", "junit", "ctrf", "summary", "": break
      case let other: throw UnderstudyError("report", "unknown report format \"\(other)\" (known: html, junit, ctrf, summary, allure, otel, iso29119)")
      }
    }
    return out
  }
}

public enum ReportWriter {
  public static let htmlFileName = "report.html"
  public static let junitFileName = "junit.xml"
  public static let ctrfFileName = "ctrf.json"
  public static let summaryFileName = "summary.md"
  public static let allureFolderName = AllureReport.folderName
  public static let otelFileName = OTelTrace.fileName

  /// Writes all four reports into `runDir` (created if missing), plus the `extra` ones. Screenshot paths in the result are
  /// relative to `runDir`, so the folder can be zipped and opened elsewhere.
  public static func write(_ r: RunResult, runDir: URL, extra: ExtraReports = []) throws {
    try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
    if extra.contains(.allure) { try AllureReport.write(r, runDir: runDir) }
    if extra.contains(.otel) { try OTelTrace.write(r, runDir: runDir) }
    if extra.contains(.iso29119) { try ISO29119Report.write(r, runDir: runDir) }
    let files: [(String, Data)] = [
      (htmlFileName, Data(HTMLReport.render(r, runDir: runDir).utf8)),
      (junitFileName, Data(JUnitReport.render(r).utf8)),
      (ctrfFileName, try CTRFReport.render(r)),
      (summaryFileName, Data(MarkdownSummary.render(r).utf8)),
    ]
    for (name, data) in files {
      try data.write(to: runDir.appendingPathComponent(name), options: .atomic)
    }
  }
}
