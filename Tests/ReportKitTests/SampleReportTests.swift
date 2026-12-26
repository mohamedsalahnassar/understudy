// Writes a sample report into build/report-sample, to look at after a change of design/. Skipped unless asked:
//   WRITE_REPORT_SAMPLE=1 swift test --filter ReportKitTests
import Foundation
import Testing
import UnderstudyCore
@testable import ReportKit

private let wantsSamples = ProcessInfo.processInfo.environment["WRITE_REPORT_SAMPLE"] == "1"

private var repoRoot: URL {
  URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
}

@Suite struct SampleReportTests {
  @Test(.enabled(if: wantsSamples))
  func writeSampleReport() throws {
    try ReportWriter.write(Fixtures.failed, runDir: repoRoot.appendingPathComponent("build/report-sample"))
  }
}
