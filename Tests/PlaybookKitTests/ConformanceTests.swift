// Runs the parser over the official Cucumber Gherkin testdata and compares against its expected "pickles"
// (the compiled scenarios: background prepended, outlines expanded, tags inherited). Skipped unless the
// testdata has been cloned: git clone --depth 1 https://github.com/cucumber/gherkin vendor/gherkin
import Foundation
import Testing
import UnderstudyCore
@testable import PlaybookKit

private let repoRoot = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let testdata = repoRoot.appendingPathComponent("vendor/gherkin/testdata")
private let hasTestdata = FileManager.default.fileExists(atPath: testdata.path)

private struct Envelope: Decodable {
  struct Cell: Decodable { var value: String }
  struct Row: Decodable { var cells: [Cell] }
  struct Table: Decodable { var rows: [Row] }
  struct Doc: Decodable { var content: String }
  struct Argument: Decodable { var dataTable: Table?; var docString: Doc? }
  struct Step: Decodable { var text: String; var argument: Argument? }
  struct Tag: Decodable { var name: String }
  struct Pickle: Decodable { var name: String; var steps: [Step]; var tags: [Tag] }
  var pickle: Pickle?
}

private struct Case: Equatable, CustomStringConvertible {
  struct Step: Equatable { var text: String; var table: [[String]]?; var doc: String? }
  var name: String
  var tags: [String]
  var steps: [Step]
  var description: String { "\(name) \(tags) \(steps)" }
}

private func expected(_ url: URL) throws -> [Case] {
  try String(contentsOf: url, encoding: .utf8).split(separator: "\n").compactMap { line in
    try JSONDecoder().decode(Envelope.self, from: Data(line.utf8)).pickle.map { p in
      Case(name: p.name, tags: p.tags.map(\.name), steps: p.steps.map { s in
        .init(text: s.text, table: s.argument?.dataTable?.rows.map { $0.cells.map(\.value) }, doc: s.argument?.docString?.content)
      })
    }
  }
}

private func actual(_ url: URL) throws -> [Case] {
  let syntax: GherkinSyntax = url.pathExtension == "md" ? .markdown : .classic
  let lines = TextUtil.lines(try String(contentsOf: url, encoding: .utf8))
  let doc = try GherkinParser.document(lines: lines, syntax: syntax, fileName: url.lastPathComponent, language: "en")
  guard let feature = doc.feature else { return [] }
  return PlaybookParser.compile(feature).map { s in
    Case(name: s.name.replacingOccurrences(of: " \\[row \\d+\\]$", with: "", options: .regularExpression), tags: s.tags,
         steps: s.steps.map { .init(text: $0.text, table: $0.dataTable, doc: $0.docString) })
  }
}

private func files(_ folder: String, suffix: String) throws -> [URL] {
  try FileManager.default.contentsOfDirectory(at: testdata.appendingPathComponent(folder), includingPropertiesForKeys: nil)
    .filter { $0.lastPathComponent.hasSuffix(suffix) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
}

@Suite(.enabled(if: hasTestdata, "vendor/gherkin is not cloned"))
struct GherkinConformanceTests {
  private func run(_ suffix: String) throws {
    let all = try files("good", suffix: suffix)
    var failures: [String] = []
    var scenarios = 0, steps = 0
    for file in all {
      let pickles = URL(fileURLWithPath: file.path + ".pickles.ndjson")
      do {
        let want = FileManager.default.fileExists(atPath: pickles.path) ? try expected(pickles) : []
        let got = try actual(file)
        scenarios += want.count
        steps += want.reduce(0) { $0 + $1.steps.count }
        if got != want {
          let at = zip(got, want).first { $0 != $1 }
          failures.append("\(file.lastPathComponent): " + (at.map { "got \($0.0)\n  want \($0.1)" } ?? "\(got.count) scenarios, want \(want.count)"))
        }
      } catch {
        failures.append("\(file.lastPathComponent): \(error)")
      }
    }
    print("CONFORMANCE good/*\(suffix): \(all.count - failures.count)/\(all.count) match the reference pickles (\(scenarios) scenarios, \(steps) steps compared)")
    #expect(!all.isEmpty && steps > 0)
    #expect(failures.isEmpty, Comment(rawValue: failures.joined(separator: "\n")))
  }

  @Test func classicGood() throws { try run(".feature") }
  @Test func markdownGood() throws { try run(".feature.md") }

  @Test func badFilesAreRejected() throws {
    let all = try files("bad", suffix: ".feature")
    let accepted = all.filter { (try? actual($0)) != nil }.map(\.lastPathComponent)
    print("CONFORMANCE bad/*.feature: \(all.count - accepted.count)/\(all.count) rejected")
    #expect(!all.isEmpty)
    #expect(accepted.isEmpty, "accepted: \(accepted)")
  }

  /// Converting every good classic file to Markdown and back keeps the compiled scenarios.
  @Test func roundTripOfGoodFiles() throws {
    let all = try files("good", suffix: ".feature")
    var failures: [String] = []
    var total = 0
    for file in all {
      guard let before = try? actual(file), !before.isEmpty else { continue }
      total += 1
      do {
        let text = try String(contentsOf: file, encoding: .utf8)
        let md = try PlaybookConverter.markdown(fromFeature: text, meta: PlaybookMeta(id: "x"), fileName: file.lastPathComponent)
        let back = try PlaybookConverter.markdownToFeature(md)
        let lines = TextUtil.lines(back)
        let doc = try GherkinParser.document(lines: lines, syntax: .classic, fileName: "back.feature", language: "en")
        let after = PlaybookParser.compile(doc.feature!).map { s in
          Case(name: s.name.replacingOccurrences(of: " \\[row \\d+\\]$", with: "", options: .regularExpression), tags: s.tags,
               steps: s.steps.map { .init(text: $0.text, table: $0.dataTable, doc: $0.docString) })
        }
        if after != before { failures.append("\(file.lastPathComponent): \(zip(after, before).first { $0 != $1 }.map { "got \($0.0)\n  want \($0.1)" } ?? "count \(after.count)/\(before.count)")") }
      } catch {
        failures.append("\(file.lastPathComponent): \(error)")
      }
    }
    print("CONFORMANCE round trip .feature -> .feature.md -> .feature: \(total - failures.count)/\(total) keep their scenarios")
    #expect(failures.isEmpty, Comment(rawValue: failures.joined(separator: "\n")))
  }
}
