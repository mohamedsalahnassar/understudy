import Engine
import Foundation
import Testing
import UnderstudyCore
@testable import UnderstudyCLI

@Suite struct CITests {
  let project: Project
  init() throws { project = try Project() }
  var demo: String { project.url.appendingPathComponent("playbooks/demo.feature.md").path }

  @Test func offlineUnlessSet() throws {
    let c = try #require(try RootCommand.parseAsRoot(["run", "a", "--ci", "-o", "x"]) as? RunCommand)
    #expect(c.policy == nil && c.ci && c.output == "x")
    #expect(throws: (any Error).self) { try RootCommand.parseAsRoot(["run", "a", "-o", "x"]) }
  }

  @Test func refusesDraftsAndBrokenPlaybooks() throws {
    #expect(CIGate.refusal(demo) == nil)
    try project.add("draft.feature.md", playbookText.replacingOccurrences(of: "## Scenario", with: "`@import-todo`\n## Scenario"))
    try project.add("broken.feature.md", "# Feature: x\n")
    let files = ["draft", "broken"].map { project.url.appendingPathComponent("\($0).feature.md").path }
    let p = try #require(CIGate.problems(files + [demo]))
    #expect(p[files[0]]?.contains("import-todo") == true && p[files[1]]?.contains("invalid-playbook") == true && p[demo] == nil)
    #expect(CIGate.problems([demo]) == nil)
  }

  @Test func playbooksThatNeverRanAreErrorsInTheMergedReports() throws {
    let out = project.url.appendingPathComponent("out"), o = RunOutput(json: false, ciFolder: out)
    o.finished(demo, nil, runDir: nil, reason: "no <device> & no luck")
    o.finished(demo, nil, runDir: nil, reason: CIGate.sibling)
    #expect(o.close(exitCode: 2) == 2)
    let x = try XMLDocument(contentsOf: out.appendingPathComponent("junit.xml")), root = try #require(x.rootElement())
    #expect(root.attribute(forName: "tests")?.stringValue == "2" && root.attribute(forName: "errors")?.stringValue == "2")
    #expect(root.elements(forName: "testsuite").count == 2)
    #expect(try x.nodes(forXPath: "//error/@message").first?.stringValue?.contains("no <device> & no luck") == true)
    let j = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: out.appendingPathComponent("ctrf.json"))) as? [String: Any])
    let summary = try #require((j["results"] as? [String: Any])?["summary"] as? [String: Any])
    #expect(summary["failed"] as? Int == 2 && summary["tests"] as? Int == 2)
    let s = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: out.appendingPathComponent("summary.json"))) as? [String: Any])
    #expect(s["exitCode"] as? Int == 2 && s["error"] as? String == "no <device> & no luck")
  }

  @Test func screenshotPathsLeadFromTheMergedFile() throws {
    let one = Data(#"{"results":{"summary":{"tests":1,"failed":1,"start":5,"stop":9,"duration":4},"tests":[{"name":"a","screenshot":"steps/1.png","steps":[{"name":"s","extra":{"screenshot":"steps/1.png"}}]}]}}"#.utf8)
    let m = try #require(JSONSerialization.jsonObject(with: CIReports.ctrf([(one, "runs/a/"), (one, "runs/b/")])) as? [String: Any])
    let r = try #require(m["results"] as? [String: Any]), tests = try #require(r["tests"] as? [[String: Any]])
    #expect(tests.map { $0["screenshot"] as? String } == ["runs/a/steps/1.png", "runs/b/steps/1.png"])
    #expect(((tests[1]["steps"] as? [[String: Any]])?.first?["extra"] as? [String: Any])?["screenshot"] as? String == "runs/b/steps/1.png")
    #expect((r["summary"] as? [String: Any])?["tests"] as? Int == 2)
  }
}
