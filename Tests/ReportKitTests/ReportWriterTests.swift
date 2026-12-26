import Foundation
import Testing
import UnderstudyCore
@testable import ReportKit

private struct Output {
  let dir: URL
  let html: String, junit: String, summary: String
  let ctrf: [String: Any]
  let ctrfText: String

  init(_ result: RunResult) throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent("reportkit-\(UUID().uuidString)")
    try ReportWriter.write(result, runDir: dir)
    func read(_ name: String, in dir: URL) throws -> String {
      try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
    }
    html = try read("report.html", in: dir)
    junit = try read("junit.xml", in: dir)
    summary = try read("summary.md", in: dir)
    ctrfText = try read("ctrf.json", in: dir)
    ctrf = try #require(try JSONSerialization.jsonObject(with: Data(ctrfText.utf8)) as? [String: Any])
  }

  var all: [String] { [html, junit, summary, ctrfText] }
}

private func results(_ ctrf: [String: Any]) throws -> [String: Any] {
  try #require(ctrf["results"] as? [String: Any])
}

private func xmlDocument(_ text: String) throws -> XMLDocument {
  try XMLDocument(xmlString: text, options: [])
}

private func escaped(_ s: String) -> String { escapeMarkup(s) }

@Suite struct ReportWriterTests {
  @Test(arguments: [false, true])
  func htmlContainsEveryStep(failing: Bool) throws {
    let result = failing ? Fixtures.failed : Fixtures.passed
    let out = try Output(result)
    for (i, scenario) in result.scenarios.enumerated() {
      #expect(out.html.contains(escaped(scenario.name)))
      for step in scenario.steps {
        #expect(out.html.contains("id=\"s\(i + 1)-\(step.index)\""))
        #expect(out.html.contains(escaped(step.text)))
        if let by = step.resolvedBy { #expect(out.html.contains(escaped(by))) }
        if let shot = step.screenshotPath { #expect(out.html.contains("href=\"\(shot)\"")) }
      }
    }
    #expect(out.html.contains("<th scope=\"col\""))
    #expect(out.html.contains("prefers-color-scheme: dark"))
    #expect(out.html.contains("alt=\"Screen after step 1:"))
    #expect(!out.html.contains("<script"))
    #expect(!out.html.contains("<link "), "the report must be self-contained")
  }

  @Test(arguments: [false, true])
  func junitIsWellFormedAndCounts(failing: Bool) throws {
    let result = failing ? Fixtures.failed : Fixtures.passed
    let doc = try xmlDocument(try Output(result).junit)
    let suites = try doc.nodes(forXPath: "/testsuites/testsuite")
    #expect(suites.count == 1)
    let suite = try #require(suites.first as? XMLElement)
    #expect(suite.attribute(forName: "tests")?.stringValue == "\(result.scenarios.count)")
    #expect(suite.attribute(forName: "failures")?.stringValue == (failing ? "1" : "0"))
    #expect(suite.attribute(forName: "errors")?.stringValue == "0")
    #expect(try doc.nodes(forXPath: "//testcase").count == result.scenarios.count)
    let failures = try doc.nodes(forXPath: "//testcase/failure")
    #expect(failures.count == (failing ? 1 : 0))
    if failing {
      let failure = try #require(failures.first as? XMLElement)
      #expect(failure.attribute(forName: "type")?.stringValue == "assertionFailed")
      let message = try #require(failure.attribute(forName: "message")?.stringValue)
      #expect(message.contains("Step 4 failed: Then I should see \"Welcome back, Bob\""))
    }
    let log = try #require(try doc.nodes(forXPath: "//testcase/system-out").first?.stringValue)
    #expect(log.contains("1. Given I am on the login tab"))
  }

  @Test(arguments: [false, true])
  func ctrfHasRequiredFields(failing: Bool) throws {
    let result = failing ? Fixtures.failed : Fixtures.passed
    let out = try Output(result)
    #expect(out.ctrf["reportFormat"] as? String == "CTRF")
    #expect(out.ctrf["specVersion"] as? String == "1.0.0")
    let r = try results(out.ctrf)
    #expect((r["tool"] as? [String: Any])?["name"] as? String == Brand.productName)
    let summary = try #require(r["summary"] as? [String: Any])
    for key in ["tests", "passed", "failed", "pending", "skipped", "other", "start", "stop"] {
      #expect(summary[key] is Int, "summary.\(key)")
    }
    #expect(summary["failed"] as? Int == (failing ? 1 : 0))
    let tests = try #require(r["tests"] as? [[String: Any]])
    #expect(tests.count == result.scenarios.count)
    for test in tests {
      #expect(test["name"] is String && test["status"] is String && test["duration"] is Int)
      #expect((test["extra"] as? [String: Any])?["lanes"] != nil)
    }
    let extra = try #require(r["extra"] as? [String: Any])
    #expect(extra["modelCalls"] as? Int == result.modelCalls)
    #expect((extra["lanes"] as? [String: Int])?["L0"] != nil)
  }

  @Test func summaryListsFailures() throws {
    let out = try Output(Fixtures.failed)
    #expect(out.summary.hasPrefix("## Login (sample data): failed"))
    #expect(out.summary.contains("1 of 2 scenarios passed"))
    #expect(out.summary.contains("`Then I should see \"Welcome back, Bob\"`"))
    #expect(try !Output(Fixtures.passed).summary.contains("What went wrong"))
  }

  @Test func secretEnvironmentKeysAreNeverWritten() throws {
    let out = try Output(Fixtures.failed)
    for text in out.all {
      #expect(!text.contains("must-not-appear"))
      #expect(!text.lowercased().contains("openai_api_token"))
      #expect(!text.contains("MySecretThing"))
      #expect(!text.contains("db_Password"))
    }
    #expect(out.html.contains("appVersion"))
  }

  @Test func hostileTextIsEscaped() throws {
    var scenario = Fixtures.passedScenario
    scenario.name = "<script>alert(1)</script> | @someone \u{1}"
    scenario.status = .error
    scenario.steps = [Fixtures.step(1, "When", "a & b <img src=x onerror=y> ]]> \u{0}", lane: .tree, ms: 5,
                                    status: .error, deviation: .infrastructure, message: "bad \u{B} thing")]
    var result = Fixtures.run([scenario], status: .error)
    result.scenarios[0].steps[0].screenshotPath = "javascript:alert(1)//x.png"
    let out = try Output(result)
    #expect(!out.html.contains("<script>"))
    #expect(!out.html.contains("<img src=x"))
    #expect(!out.html.contains("href=\"javascript:"))
    let doc = try xmlDocument(out.junit)
    #expect(try doc.nodes(forXPath: "//testcase/error").count == 1)
    #expect(!out.summary.contains("<script>"))
    #expect(!out.summary.contains("@someone"))
    #expect((try results(out.ctrf)["summary"] as? [String: Any])?["failed"] as? Int == 1)
  }

  @Test func screenshotPathsOutsideTheRunDirectoryAreDropped() {
    let dir = URL(fileURLWithPath: "/tmp/run")
    #expect(relativeArtifactPath("steps/001.png", runDir: dir) == "steps/001.png")
    #expect(relativeArtifactPath("/tmp/run/steps/001.png", runDir: dir) == "steps/001.png")
    #expect(relativeArtifactPath("/etc/passwd", runDir: dir) == nil)
    #expect(relativeArtifactPath("../other/x.png", runDir: dir) == nil)
    #expect(relativeArtifactPath(nil, runDir: dir) == nil)
  }

  @Test func runThatFailedBeforeAnyScenarioIsNotGreen() throws {
    let out = try Output(Fixtures.run([], status: .error))
    #expect(try xmlDocument(out.junit).nodes(forXPath: "//testcase/error").count == 1)
    let summary = try #require(try results(out.ctrf)["summary"] as? [String: Any])
    #expect(summary["failed"] as? Int == 1)
    #expect(summary["tests"] as? Int == 1)
    #expect(out.html.contains("No scenarios ran"))
  }

  @Test func percentilesUseNearestRank() {
    #expect(percentile([], 50) == nil)
    #expect(percentile([10], 95) == 10)
    #expect(percentile([4, 1, 3, 2], 50) == 2)
    #expect(percentile((1...100).map(Double.init), 95) == 95)
  }

  @Test func modelCallsIgnoreFreeLanes() {
    let step = Fixtures.step(1, "When", "x", lane: .heuristic, ms: 1,
                             models: [ModelUsage(provider: "heuristic", lane: .heuristic, latencyMs: 0), Fixtures.treeCall])
    #expect(modelCalls(in: [step]) == 1)
  }
}
