// The playbooks in the repository must parse, validate, and stay within the step phrasebook
// (skills/understudy-import/references/step-phrasebook.md), so they run without a model.
import Foundation
import Testing
import UnderstudyCore
@testable import PlaybookKit

private let repoRoot = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let playbooks = repoRoot.appendingPathComponent("playbooks/wdio")

/// The canonical and accepted forms of the phrasebook, P1–P10 and A1–A5.
private let phrasebook: [String] = [
  "the app is launched", "I (launch|open) the app",
  "I (tap|press|click)( on)?( the)? \"[^\"]+\"( (button|link|switch|field|option|tab))?",
  "I tap on the [^\" ]+ tab", "I open the \"[^\"]+\" tab",
  "I (enter|type) \"[^\"]*\" (into|in)( the)? \"[^\"]+\"( (field|input))?",
  "I fill( in)?( the)? \"[^\"]+\"( field)? with \"[^\"]*\"",
  "I clear( the)? \"[^\"]+\"( field)?",
  "I scroll (down|up)", "I swipe (left|right|up|down)", "I swipe (left|right) on( the)? \"[^\"]+\"", "I (long press|press and hold)( on)?( the)? \"[^\"]+\"", "I wait [0-9.]+ seconds?", "I go back",
  "I( should)? see \"[^\"]+\"", "I (should not|do not) see \"[^\"]+\"",
  "the \"[^\"]+\"( field)? should (contain|show) \"[^\"]*\"",
  "(the )?\"[^\"]+\"( field)? should (be|equal)( exactly)? \"[^\"]*\"",
  "I should be on the \"?[^\"]+?\"? screen",
]

private func inPhrasebook(_ text: String) -> Bool {
  phrasebook.contains { text.range(of: "^(?i:\($0))\\.?$", options: .regularExpression) != nil }
}

private func all() throws -> [URL] {
  try FileManager.default.contentsOfDirectory(at: playbooks, includingPropertiesForKeys: nil)
    .filter { $0.lastPathComponent.hasSuffix(".feature.md") }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
}

@Suite struct ShippedPlaybookTests {
  @Test func allValidate() throws {
    let files = try all()
    #expect(Set(files.map(\.lastPathComponent)).isSuperset(of:
      ["login.feature.md", "signup.feature.md", "login-wrong-message.feature.md", "forms.feature.md"]))
    var ids = Set<String>()
    for file in files {
      let p = try PlaybookParser.parse(fileAt: file)
      #expect(PlaybookValidator.validate(p) == [], "\(file.lastPathComponent)")
      #expect(p.meta.app == ["ios": "org.wdiodemoapp", "android": "com.wdiodemoapp"])
      #expect(p.meta.source?.contains("993f1af009aba86f31beb26296b7bc40074eddbc") == true)
      #expect(ids.insert(p.meta.id).inserted, "duplicate id \(p.meta.id)")
    }
  }

  @Test func everyStepIsInThePhrasebook() throws {
    for file in try all() {
      let p = try PlaybookParser.parse(fileAt: file)
      for step in p.scenarios.flatMap(\.steps) {
        var text = step.text
        for (name, value) in p.meta.data { text = text.replacingOccurrences(of: "${\(name)}", with: value) }
        #expect(inPhrasebook(text), "\(file.lastPathComponent):\(step.line): \(text)")
      }
    }
  }

  @Test func phrasebookMatcherRejectsAbstractSteps() {
    for text in ["I enter valid login credentials", "I should see a Success alert", "I am on the login tab"] {
      #expect(!inPhrasebook(text), "\(text)")
    }
  }

  @Test func phrasebookMatcherKnowsTheExactCheck() {
    for text in ["the \"total\" field should be \"12 EUR\"", "the \"switch\" should equal exactly \"1\"", "the \"email\" field should be \"\""] {
      #expect(inPhrasebook(text), "\(text)")
    }
  }

  @Test func wrongMessageDiffersOnlyInTheExpectation() throws {
    let good = try PlaybookParser.parse(fileAt: playbooks.appendingPathComponent("login.feature.md")).scenarios[0].steps.map(\.text)
    let bad = try PlaybookParser.parse(fileAt: playbooks.appendingPathComponent("login-wrong-message.feature.md")).scenarios[0].steps.map(\.text)
    #expect(bad.last == "I should see \"Welcome back, tester!\"")
    #expect(Array(good.prefix(bad.count - 1)) == Array(bad.dropLast()))
  }
}

@Suite struct SpecTests {
  private func read(_ path: String) throws -> String {
    try String(contentsOf: repoRoot.appendingPathComponent(path), encoding: .utf8)
  }

  @Test func exampleInTheSpecIsValid() throws {
    let spec = try read("docs/spec/PLAYBOOK_FORMAT.md")
    let example = try #require(spec.components(separatedBy: "````markdown\n").dropFirst().first?.components(separatedBy: "\n````").first)
    let p = try PlaybookParser.parse(text: example, path: "example.feature.md")
    #expect(PlaybookValidator.validate(p) == [])
    #expect(p.scenarios.map(\.name) == ["Successful login", "Rejected input [row 1]"])
  }

  @Test func theSkillCarriesTheSameSpec() throws {
    #expect(try read("skills/understudy-import/references/PLAYBOOK_FORMAT.md") == read("docs/spec/PLAYBOOK_FORMAT.md"))
    #expect(try read("skills/understudy-explore/references/step-phrasebook.md") == read("skills/understudy-import/references/step-phrasebook.md"))
  }

  @Test func theSkillFollowsTheAgentSkillsFormat() throws {
    let skill = try read("skills/understudy-import/SKILL.md")
    let header = try #require(skill.components(separatedBy: "---\n").dropFirst().first)
    #expect(header.contains("name: understudy-import\n"))
    let description = try #require(header.components(separatedBy: "description: ").last?.components(separatedBy: "\n").first)
    #expect(!description.isEmpty && description.count <= 1024)
    #expect(skill.split(separator: "\n").count < 500)
  }

  @Test func schemaIsJSONAndNamesEveryKeyTheParserReads() throws {
    let schema = try #require(try JSONSerialization.jsonObject(with: Data(read("docs/spec/playbook.schema.json").utf8)) as? [String: Any])
    let properties = try #require(schema["properties"] as? [String: Any])
    for key in ["id", "title", "app", "platforms", "tags", "requires", "provides", "data", "source", "notes",
                "invalidates", "setup", "teardown", "assertions", "env", "tools", "launch"] {
      #expect(properties[key] != nil, "\(key)")
    }
  }
}
