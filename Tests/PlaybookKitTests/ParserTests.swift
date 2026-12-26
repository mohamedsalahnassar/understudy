import Foundation
import Testing
import UnderstudyCore
@testable import PlaybookKit

private let sample = """
---
id: login
title: "Login: happy path"
app:
  ios: org.example.app
  android: com.example.app
tags: [smoke]
data:
  user: test@example.com
  pin: 007
  password: secret:demo-password
reset: perScenario
matrix: {os: [17, 18]}
---
# Feature: Login

Some prose about the feature.

## Background:

* Given the app is launched

`@smoke` `@auth`
## Scenario: Successful login

<!-- When I log in -->
* When I enter "${user}" into the "email" field
* And I tap "button-LOGIN"
* Then I should see "Success"
* But I should not see "Error"

## Notes for the agent

The login button may be under the keyboard.

### Step detail

> ```ts
> await login();
> ```

## Scenario Outline: Rejects <kind>

* When I enter "<value>" into the "email" field
* Then I should see "<message>"

### Examples:

  | kind  | value | message |
  | ----- | ----- | ------- |
  | empty |       | required |
  | junk  | abc   | invalid |
"""

private func parseError(_ text: String, path: String) -> String {
  do {
    _ = try PlaybookParser.parse(text: text, path: path)
    return "no error"
  } catch {
    return "\(error)"
  }
}

@Suite struct ParserTests {
  @Test func frontMatter() throws {
    let m = try PlaybookParser.parse(text: sample, path: "/tmp/login.feature.md").meta
    #expect(m.id == "login")
    #expect(m.title == "Login: happy path")
    #expect(m.app == ["ios": "org.example.app", "android": "com.example.app"])
    #expect(m.platforms == [.ios, .android])
    #expect(m.tags == ["smoke"])
    #expect(m.data == ["user": "test@example.com", "pin": "007", "password": "secret:demo-password"])
    #expect(m.extra["reset"] == "perScenario")
    #expect(m.extra["matrix"] == #"{"os":["17","18"]}"#)
  }

  @Test func backgroundOutlineKeywordsAndLines() throws {
    let p = try PlaybookParser.parse(text: sample, path: "/tmp/login.feature.md")
    #expect(p.featureName == "Login")
    #expect(p.featureDescription == "Some prose about the feature.")
    #expect(p.scenarios.map(\.name) == ["Successful login", "Rejects empty [row 1]", "Rejects junk [row 2]"])
    let first = p.scenarios[0]
    #expect(first.tags == ["@smoke", "@auth"])
    #expect(first.steps.map(\.text) == ["the app is launched", "I enter \"${user}\" into the \"email\" field",
                                        "I tap \"button-LOGIN\"", "I should see \"Success\"", "I should not see \"Error\""])
    #expect(first.steps.map(\.keyword) == [.given, .when, .and, .then, .but])
    #expect(first.steps.map(\.effectiveKeyword) == [.given, .when, .when, .then, .then])
    let source = TextUtil.lines(sample)
    for step in first.steps {
      #expect(source[step.line - 1].hasSuffix(step.text), "line \(step.line)")
    }
    let row = p.scenarios[2]
    #expect(row.steps.map(\.text) == ["the app is launched", "I enter \"abc\" into the \"email\" field", "I should see \"invalid\""])
    #expect(source[row.line - 1].contains("junk"))
  }

  @Test func notesSectionIsNotGherkin() throws {
    let text = """
      # Feature: F
      ## Scenario: S
      * Given a
      * Then b
      ## Notes for the agent
      * Given this is only a note
      ### Scenario inside notes without a colon is still notes
      | not | a table |
      `@tagged`
      ## Scenario: T
      * Then c
      """
    let p = try PlaybookParser.parse(text: text, path: "n.feature.md")
    #expect(p.scenarios.map(\.name) == ["S", "T"])
    #expect(p.scenarios[0].steps.map(\.text) == ["a", "b"])
    #expect(p.scenarios[1].tags == ["@tagged"])
    #expect(p.meta.notes == "* Given this is only a note\n### Scenario inside notes without a colon is still notes\n| not | a table |")
  }

  @Test func htmlCommentsProseAndFencesAreIgnored() throws {
    let text = """
      # Feature: F

      ```bash
      * Given not a step
      ```

      ## Scenario: S
      A paragraph.
      - a list item that is not a step
      * Given a
      <!--
      * When a commented-out step
      -->
      * Then b <!-- trailing -->
      """
    let p = try PlaybookParser.parse(text: text, path: "c.feature.md")
    #expect(p.scenarios[0].steps.map(\.text) == ["a", "b"])
  }

  @Test func docStringsAndDataTables() throws {
    let text = """
      # Feature: F
      ## Scenario: S
      * When I send
        ```json
        {"a": 1}

          indented
        ```
      * Then I see
        | name | value |
        | ---- | ----- |
        | a\\|b | 1     |
      """
    let s = try PlaybookParser.parse(text: text, path: "d.feature.md").scenarios[0].steps
    #expect(s[0].docString == "{\"a\": 1}\n\n  indented")
    #expect(s[1].dataTable == [["name", "value"], ["a|b", "1"]])
  }

  @Test func crlfAndByteOrderMark() throws {
    let p = try PlaybookParser.parse(text: "\u{FEFF}" + sample.replacingOccurrences(of: "\n", with: "\r\n"), path: "x.feature.md")
    #expect(p.meta.id == "login")
    #expect(p.scenarios.count == 3)
  }

  @Test func classicFeatureGetsIdFromFileName() throws {
    let p = try PlaybookParser.parse(text: "Feature: Login\n\n  Scenario: ok\n    Given x\n    * y\n    Then z\n", path: "/a/Log In.feature")
    #expect(p.meta.id == "log-in")
    #expect(p.meta.title == "Login")
    #expect(p.scenarios[0].steps.map(\.keyword) == [.given, .star, .then])
    #expect(p.scenarios[0].steps.map(\.effectiveKeyword) == [.given, .given, .then])
  }

  @Test func otherLanguages() throws {
    let classic = try PlaybookParser.parse(
      text: "# language: fr\nFonctionnalité: F\n  Scénario: S\n    Soit a\n    Alors b\n", path: "f.feature")
    #expect(classic.scenarios[0].steps.map(\.keyword) == [.given, .then])
    let markdown = try PlaybookParser.parse(
      text: "---\nid: f\nlanguage: fr\n---\n# Fonctionnalité: F\n## Scénario: S\n* Soit a\n* Alors b\n", path: "f.feature.md")
    #expect(markdown.scenarios[0].steps.map(\.text) == ["a", "b"])
  }

  @Test func errorsCarryFileAndLine() {
    #expect(parseError("---\nid: x\n", path: "login.feature.md").contains("login.feature.md:1:"))
    #expect(parseError("---\nid: x\nbad: [1, 2\n---\n# Feature: F\n", path: "a.feature.md").contains("a.feature.md:"))
    #expect(parseError("---\nplatforms: [web]\n---\n# Feature: F\n", path: "a.feature.md").contains("a.feature.md:2:"))
    #expect(parseError("Feature: F\nScenario: S\n  Given a\n  oops\n", path: "/x/b.feature").contains("b.feature:4:"))
    #expect(parseError("Feature: F\nScenario: S\n  Given a\n    | a | b |\n    | c |\n", path: "b.feature").contains("b.feature:5:"))
    #expect(parseError("# Feature: F\n## Scenario: S\n* Given a\n  ```\n  never closed\n", path: "c.feature.md").contains("c.feature.md:4:"))
    #expect(parseError("", path: "empty.feature").contains("no Feature"))
  }

  @Test func fileAt() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("pk-\(UUID().uuidString).feature.md")
    try sample.write(to: url, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: url) }
    let p = try PlaybookParser.parse(fileAt: url)
    #expect(p.path == url.path)
    #expect(throws: UnderstudyError.self) { try PlaybookParser.parse(fileAt: URL(fileURLWithPath: "/nonexistent.feature")) }
  }
}

@Suite struct ValidatorTests {
  private func problems(_ text: String, path: String = "v.feature.md") throws -> [String] {
    PlaybookValidator.validate(try PlaybookParser.parse(text: text, path: path))
  }

  private let good = "---\nid: v\napp:\n  ios: a.b\ndata:\n  who: me\n---\n# Feature: F\n## Scenario: S\n* Given ${who} and <who>\n* Then ok\n"

  @Test func validPlaybook() throws {
    #expect(try problems(good).isEmpty)
  }

  @Test func reportsEachProblem() throws {
    let text = """
      ---
      platforms: [ios, android]
      app:
        ios: a.b
      ---
      # Feature: F
      ## Scenario: S
      * When I enter "${missing}" into the "x" field
      ## Scenario: S
      ## Scenario Outline: O
      * Then <nothing>
      """
    let p = try problems(text)
    for fragment in ["`id` is missing", "platform `android`", "unknown placeholder `missing`", "unknown placeholder `nothing`",
                     "duplicate scenario name \"S\"", "has no steps", "has no Then step"] {
      #expect(p.contains { $0.contains(fragment) }, "\(fragment) not in \(p)")
    }
    #expect(p.contains { $0.hasPrefix("v.feature.md:8: ") })
  }

  @Test func aThenThatOnlyActsAssertsNothing() throws {
    func with(_ then: String, tag: String = "") -> String { good.replacingOccurrences(of: "* Then ok", with: "* Then \(then)").replacingOccurrences(of: "## Scenario", with: "\(tag)## Scenario") }
    for then in ["I tap \"OK\"", "I dismiss the dialog", "tap \"OK\""] {
      #expect(try problems(with(then)).contains { $0.contains("asserts nothing") }, "\(then)")
      #expect(try problems(with(then, tag: "`@action-only`\n")) == [], "\(then)")
    }
    for then in ["I should see \"OK\"", "the menu opens", "I tap \"OK\" and the dialog is closed", "I tap \"OK\"\n* And I should not see \"OK\""] {
      #expect(try problems(with(then)) == [], "\(then)")
    }
    #expect(try problems(good.replacingOccurrences(of: "* Then ok\n", with: "").replacingOccurrences(of: "id: v", with: "id: v\ntags: [action-only]")) == [])
  }

  @Test func missingAppAndScenarios() throws {
    let p = try problems("---\nid: v\n---\n# Feature: F\n")
    #expect(p.contains { $0.contains("`app` is missing") })
    #expect(p.contains { $0.contains("no scenarios") })
  }

  @Test func stubAnswersKeepTheirTypes() throws {
    let text = "---\nid: a\napp:\n  ios: a.b\nstubs:\n  routes:\n    - { on: \"GET /x\", body: { n: 3, ok: true, s: \"3\", none: null } }\n---\n# Feature: F\n\n## Scenario: S\n\n* Then I should see \"x\"\n"
    let p = try PlaybookParser.parse(text: text, path: "a.feature.md")
    let o = try #require(JSONSerialization.jsonObject(with: Data(p.meta.extra["stubs"]!.utf8)) as? NSDictionary)
    #expect(o == ["routes": [["on": "GET /x", "body": ["n": 3, "ok": true, "s": "3", "none": NSNull()]]]])
  }
}
