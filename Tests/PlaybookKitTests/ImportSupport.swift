// Small suites written for these tests; no third-party code.
import Foundation
import Testing
import UnderstudyCore
@testable import PlaybookKit

/// Writes `files` to a temporary project and removes it afterwards.
func withProject<T>(_ files: [String: String], _ body: (URL) throws -> T) throws -> T {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("pk-suite-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: root) }
  for (path, content) in files.merging(["package.json": "{}"], uniquingKeysWith: { a, _ in a }) {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try content.write(to: url, atomically: true, encoding: .utf8)
  }
  return try body(root)
}

extension SuiteImport {
  func steps(in scenario: String) -> [String] { steps.filter { $0.scenario == scenario }.flatMap(\.steps) }
  func step(_ source: String) -> ImportedStep? { steps.first { $0.source.contains(source) } }
}

/// What must hold for every import, whatever the format.
func checkInvariants(_ r: SuiteImport, _ where_: SourceLocation = #_sourceLocation) throws {
  for p in r.playbooks {
    let parsed = try PlaybookParser.parse(text: p.markdown, path: p.name + ".feature.md")
    #expect(PlaybookValidator.validate(parsed) == p.problems, sourceLocation: where_)
    let written = p.steps.filter { $0.scenario != "Background" && $0.scenario != "Teardown" }.flatMap(\.steps)
    let background = p.steps.filter { $0.scenario == "Background" }.flatMap(\.steps).count
    #expect(parsed.scenarios.reduce(0) { $0 + $1.steps.count } == written.count + background * parsed.scenarios.filter { !$0.steps.isEmpty }.count, "every reported step is in the draft", sourceLocation: where_)
    for s in p.steps where s.status == .partial || s.status == .unsupported {
      #expect(!s.reasons.isEmpty, "\(s.source) has no reason", sourceLocation: where_)
      guard s.scenario != "Teardown" else { continue }
      for why in s.reasons { #expect(p.markdown.contains("# TODO(import): \(PlaybookConverter.comment(why))"), "\(why)", sourceLocation: where_) }
    }
  }
  let report = r.report()
  for s in r.steps { #expect(report.contains(s.location), sourceLocation: where_) }
}
