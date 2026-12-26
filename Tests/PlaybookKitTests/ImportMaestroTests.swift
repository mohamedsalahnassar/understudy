import Foundation
import Testing
import UnderstudyCore
@testable import PlaybookKit

private func flow(_ commands: String, header: String = "appId: com.shop", files: [String: String] = [:], platform: Platform? = .ios, env: [String: String] = [:]) throws -> SuiteImport {
  try withProject(files.merging(["flows/main.yaml": header + "\n---\n" + commands]) { $1 }) { root in
    let r = try MaestroImporter.importSuite(at: root.appendingPathComponent("flows/main.yaml"), target: ImportTarget(platform: platform), platformGiven: platform != nil, env: env)
    try checkInvariants(r)
    return r
  }
}

@Suite struct ImportMaestroTests {
  @Test func commonCommands() throws {
    let r = try flow("""
      - launchApp:
          clearState: true
      - tapOn: "Sign in"
      - tapOn:
          id: "emailInput"
      - inputText: "jo@example.com"
      - tapOn:
          id: "passwordInput"
      - inputText: hunter22
      - hideKeyboard
      - tapOn:
          text: ".*Log in.*"
      - extendedWaitUntil:
          visible: "Welcome, Jo"
          timeout: 5000
      - assertNotVisible: "Wrong password"
      - assertVisible:
          id: total
          text: "12 EUR"
      - scroll
      - swipe:
          direction: LEFT
      - back
      - waitForAnimationToEnd
      """, header: "appId: com.shop\nname: Sign in\ntags:\n  - smoke\n")
    #expect(r.steps.flatMap(\.steps) == [
      "Given the app is launched", "When I tap \"Sign in\"", "And I tap \"emailInput\"", "And I enter \"jo@example.com\" into the \"emailInput\" field",
      "And I tap \"passwordInput\"", "And I enter \"${password}\" into the \"passwordInput\" field", "And I tap \"Log in\"", "Then I should see \"Welcome, Jo\"",
      "And I should not see \"Wrong password\"", "And the \"total\" should contain \"12 EUR\"", "When I scroll down", "And I swipe left", "And I go back",
    ])
    #expect(r.count(.unsupported) == 0 && r.count(.partial) == 0)
    #expect(r.count(.runtime) == 2)
    #expect(r.playbooks[0].problems == [])
    #expect(!r.playbooks[0].markdown.contains("hunter22") && !r.report().contains("hunter22"))
    let p = try PlaybookParser.parse(text: r.playbooks[0].markdown, path: "x.feature.md")
    #expect(p.meta.app == ["ios": "com.shop"])
    #expect(p.meta.tags == ["smoke"])
    #expect(p.meta.extra["reset"] == "perScenario")
  }

  @Test func whatHasNoFormIsMarked() throws {
    let r = try flow("""
      - evalScript: ${output.x = 1}
      - runScript: ../setup.js
      - fancyNewCommand: 3
      - pressKey: Enter
      - inputText: "where?"
      - tapOn:
          point: "50%,50%"
      - tapOn:
          text: Buy
          index: 2
      - tapOn: "(Yes|No)"
      - tapOn:
          text: Later
          optional: true
      - assertVisible: ${output.x}
      - assertTrue: ${output.x == 1}
      - assertVisible: 'say "hi"'
      - repeat:
          while:
            notVisible: End
          commands:
            - tapOn: Next
      - runFlow: missing.yaml
      """)
    #expect(r.steps.count == 14)
    #expect(r.steps.allSatisfy { $0.status == .unsupported && $0.steps.isEmpty })
    #expect(r.step("fancyNewCommand")?.reasons == ["no playbook form for fancyNewCommand"])
    #expect(r.playbooks[0].problems.contains { $0.contains("no steps") })
  }

  @Test func partsThatAreMissingAreNamed() throws {
    let r = try flow("""
      - tapOn: {id: bioInput}
      - inputText: one
      - inputText: two
      - assertVisible: {text: Save, enabled: true}
      - extendedWaitUntil: {visible: Done, timeout: 60000}
      - assertVisible: {id: total, below: Sum}
      - assertNotVisible: {id: total, text: "3"}
      - scrollUntilVisible: {element: {text: Terms}, direction: DOWN}
      - assertVisible: "a.b"
      """)
    #expect(r.step("inputText: one")?.status == .converted)
    #expect(r.step("inputText: two")?.reasons == ["adds to the text typed before; the step replaces it"])
    for s in ["Save", "Done", "below", "scrollUntilVisible", "a.b"] { #expect(r.step(s)?.status == .partial, "\(s)") }
    #expect(r.step("assertNotVisible")?.status == .unsupported)
  }

  @Test func subFlowsAreInlinedWithTheirVariables() throws {
    let files = ["flows/shared/login.yaml": "appId: com.shop\nenv:\n  MODE: slow\n---\n- tapOn: ${WHO}\n- runFlow:\n    when:\n      true: ${MODE == 'fast'}\n    commands:\n      - tapOn: Fast\n",
                 "flows/loop.yaml": "appId: com.shop\n---\n- runFlow: loop.yaml\n"]
    let r = try flow("""
      - runFlow:
          file: shared/login.yaml
          env:
            WHO: Jo
            MODE: fast
      - runFlow: shared/login.yaml
      - runFlow: loop.yaml
      - retry:
          maxRetries: 2
          commands:
            - tapOn: Again
      - repeat:
          times: 2
          commands:
            - tapOn: Next
      - tapOn: ${UNKNOWN}
      """, header: "appId: com.shop\nenv:\n  WHO: Sam", files: files)
    #expect(r.steps.flatMap(\.steps) == ["When I tap \"Jo\"", "And I tap \"Fast\"", "And I tap \"Sam\"", "And I tap \"Again\"", "And I tap \"Next\"", "And I tap \"Next\"", "And I tap \"${UNKNOWN}\""])
    #expect(r.steps[0].location.hasPrefix("shared/login.yaml:"))
    #expect(r.step("loop.yaml")?.status == .unsupported)
    #expect(r.step("${UNKNOWN}")?.status == .partial)
    #expect(try flow("- tapOn: ${WHO}", header: "appId: a.b\nenv:\n  WHO: Sam", env: ["WHO": "Kim"]).steps[0].steps == ["When I tap \"Kim\""])
  }

  @Test func conditions() throws {
    let commands = """
      - runFlow:
          when:
            platform: Android
          commands:
            - tapOn: Allow
      - runFlow:
          when:
            visible: Cookies
          commands:
            - tapOn: Accept
            - assertNotVisible: Cookies
      - assertVisible: Home
      """
    let ios = try flow(commands), android = try flow(commands, platform: .android), both = try flow(commands, platform: nil)
    #expect(ios.steps.flatMap(\.steps) == ["Then I should see \"Home\""])
    #expect(android.steps.flatMap(\.steps) == ["When I tap \"Allow\"", "Then I should see \"Home\""])
    #expect(both.step("tapOn: Allow")?.reasons == ["only runs on one platform: Android"])
    #expect(ios.steps.filter { $0.reasons == ["only runs under a condition: visible Cookies"] }.count == 2)
  }

  @Test func textPatterns() {
    typealias L = MaestroImporter.Literal
    func literal(_ s: String) -> L { MaestroImporter.literal(s) }
    #expect(literal("Sign in") == .exact("Sign in"))
    #expect(literal(".*Sign in.*") == .exact("Sign in"))
    #expect(literal("Delete post?") == .exact("Delete post?"))
    #expect(literal("Saved. Next.") == .exact("Saved. Next."))
    #expect(literal("1\\.5 \\(new\\)") == .exact("1.5 (new)"))
    #expect(literal("v1.5") == .exact("v1.5"))
    if case .approximate("keep.browsing", _) = literal(".*keep.browsing.*") {} else { Issue.record("a wildcard inside a text") }
    for s in [".*", "a|b", "[0-9]{4}", "colou?r", "Post .* card", "\\d items"] {
      if case .none = literal(s) {} else { Issue.record("\(s) is a regular expression") }
    }
  }

  @Test func aSuiteSkipsWhatOnlyServesOthers() throws {
    try withProject(["m/a.yaml": "appId: a.b\n---\n- runFlow: parts/b.yaml\n- assertVisible: A\n", "m/parts/b.yaml": "appId: a.b\n---\n- tapOn: B\n",
                     "m/config.yaml": "flows:\n  - '**'\n", "m/broken.yaml": "appId: a.b\n---\n- tapOn: [\n"]) { root in
      let r = try MaestroImporter.importSuite(at: root.appendingPathComponent("m"), target: ImportTarget(), platformGiven: false)
      #expect(r.playbooks.map(\.name) == ["a"])
      #expect(r.parsedFiles == 2)
      #expect(Set(r.helperFiles) == ["config.yaml", "parts/b.yaml"])
      #expect(r.failedFiles.count == 1)
    }
  }
}
