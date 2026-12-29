import Foundation
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct ControlRunTests {
  private func steps(_ extra: [String], then: [String] = ["I should see \"Success\""]) -> Playbook {
    Bench.playbook(when: Array(Bench.login.dropLast()) + extra, then: then)
  }

  @Test func onlyIfActsOnlyWhenTheConditionHolds() async throws {
    let b = Bench()
    let r = try await b.run(steps(["if I see \"No such thing\", I tap \"button-LOGIN\"", "if I see \"input-email\", I tap \"button-LOGIN\""]))
    #expect(r.status == .passed, "\(r.scenarios[0].steps.compactMap(\.message))")
    let s = r.scenarios[0].steps
    #expect(s[4].status == .passed && s[4].actions.isEmpty && s[4].message?.contains("nothing was done") == true)
    #expect(s[5].actions.count == 1)
  }

  @Test func untilStopsAsSoonAsItHoldsAndFailsWhenItNeverDoes() async throws {
    let good = try await Bench().run(steps(["I tap \"button-LOGIN\" until I see \"Success\", at most 5 times"]))
    #expect(good.status == .passed, "\(good.scenarios[0].steps.compactMap(\.message))")
    #expect(good.scenarios[0].steps[4].outcomes.count == 1)
    let bad = try await Bench().run(steps(["I tap \"Login\" until I see \"Nowhere\", at most 5 times"]))
    #expect(bad.status == .failed)
    #expect(bad.scenarios[0].steps[4].deviation == .assertionFailed)
    #expect(bad.scenarios[0].steps[5].status == .skipped)
  }

  @Test func timesNamesTheRoundThatFailed() async throws {
    let r = try await Bench().run(steps(["I tap \"Ghost\" 3 times"]))
    #expect(r.status == .failed)
    #expect(r.scenarios[0].steps[4].message?.hasPrefix("time 1 of 3") == true, "\(r.scenarios[0].steps[4].message ?? "")")
  }
}

@Suite struct ProverTests {
  private func step(_ t: String) -> PlaybookStep { PlaybookStep(keyword: .star, effectiveKeyword: .when, text: t, line: 1) }

  @Test func findsTheActionTheLastChecksAreAbout() {
    #expect(Prover.lastAction(["the app is launched", "I tap \"A\"", "I should see \"B\"", "I tap \"C\"", "I should see \"D\"", "the order is there [order]"].map(step)) == 3)
    #expect(Prover.lastAction(["the app is launched", "I should see \"B\""].map(step)) == nil)
    #expect(Prover.lastAction(["I should see \"B\"", "I tap \"A\""].map(step)) == nil)
    #expect(Prover.lastAction(["I tap \"A\"", "I scroll down until I see \"B\"", "I should see \"B\""].map(step)) == 1)
  }

  /// Runs the engine for real on the pretend device; only the file is written by hand.
  private func prove(_ checks: [String], actions: [String] = Bench.login) async throws -> Proof {
    let b = Bench()
    try FileManager.default.createDirectory(at: b.root, withIntermediateDirectories: true)
    let file = b.root.appendingPathComponent("login.feature.md")
    let body = actions.map { "* When \($0)" } + checks.map { "* Then \($0)" }
    try Data(("---\nid: wdio.login\napp:\n  ios: org.wdiodemoapp\n---\n# Feature: Login\n\n## Scenario: Login\n\n" + body.joined(separator: "\n") + "\n").utf8).write(to: file)
    let request = RunRequest(playbookPath: file.path, outputRoot: "", memoryRoot: b.root.appendingPathComponent("memory").path)
    return try await Prover.prove(request, times: 2, proofRoot: b.root.appendingPathComponent("proofs/runs")) { r, _ in
      #expect(r.policy == .offline && !r.recordMemory)
      return try await Runner(device: b.device, lanes: b.lanes, memory: nil, sink: nil, secrets: b.secrets, timing: b.timing).run(try RunSession.loadPlaybook(r.playbookPath), request: r)
    }
  }

  @Test func aTestThatNoticesIsProven() async throws {
    let p = try await prove(["I should see \"Success\""])
    #expect(p.proven, "\(p.scenarios)")
    #expect(p.runDirs.count == 3)
    #expect(p.scenarios[0].omitted == "I tap \"button-LOGIN\"")
  }

  @Test func aTestThatPassesWithoutItsLastActionIsNot() async throws {
    let p = try await prove(["I should see \"Login\""], actions: Array(Bench.login.dropLast()))    // the tab bar says that on every screen
    #expect(!p.proven)
    #expect(p.scenarios[0].canFail == .no && p.scenarios[0].passes == 2)
    #expect(!p.scenarios[0].problems.isEmpty, "the reason comes from the screens")
  }

  @Test func aCheckInTheMiddleThatWasTrueAllAlongIsNamed() async throws {
    let p = try await prove(["I should see \"Success\""], actions: ["the app is launched", "I should see \"WEBDRIVER\"", "I tap \"Login\"", "I should see \"Login\"", "I should see \"Email\"",
                                                                     "I should not see \"Oops\""] + Bench.login.dropFirst(2))
    #expect(p.proven, "the last check still notices: \(p.scenarios)")
    let checks = try #require(p.scenarios[0].checks)
    #expect(checks.map(\.finding) == [.start, .already, .made, .absent, .made], "\(checks)")
    #expect(checks[1].line == 13 && checks[1].since == "I tap \"Login\"", "the tab bar says Login on every screen")
    #expect(p.runDirs.count == 3, "no extra run")
  }

  @Test(arguments: [(DeviationKind.assertionFailed, ScenarioProof.CanFail.yes), (.unexpectedScreen, .unknown), (.appStopped, .unknown)])
  func onlyACheckThatFoundSomethingElseIsAProof(_ why: DeviationKind, _ expected: ScenarioProof.CanFail) {
    let s = PlaybookScenario(name: "s", tags: [], line: 1, steps: ["I tap \"A\"", "I should see \"B\""].map(step))
    func result(_ last: Status, _ d: DeviationKind) -> ScenarioResult {
      var check = StepResult(index: 2, keyword: "Then", text: s.steps[1].text, line: 2, status: last); check.deviation = d
      return ScenarioResult(name: "s", tags: [], status: last, steps: [StepResult(index: 1, keyword: "When", text: s.steps[0].text, line: 1, status: .passed), check], durationMs: 0)
    }
    var p = ScenarioProof(name: "s", passes: 2, runs: 2, canFail: .unknown, detail: "", problems: [], learned: [])
    Prover.judge(&p, s, result(.passed, .none), result(.failed, why))
    #expect(p.canFail == expected && !p.detail.isEmpty)
  }

  private func screen(_ labels: String...) -> UITree {
    UITree(platform: .ios, screenSize: Point(x: 400, y: 800), elements: labels.enumerated().map { UIElement(ref: "e\($0)", role: "text", label: $1, frame: Rect(x: 0, y: Double($0) * 50, width: 300, height: 40)) },
           capturedAtMs: 0, captureMs: 0)
  }
  private func findings(_ steps: [(String, UITree?)], noticed: Int? = nil) -> [CheckProof.Finding] {
    CheckProofs.of(steps.enumerated().map { ($1.0, $0 + 1) }, after: steps.map(\.1), noticed: noticed).map(\.finding)
  }

  @Test func whatWasTrueBeforeEachCheck() {
    let list = screen("Mugs", "Cart"), item = screen("Red mug", "Cart")
    let launch = ("the app is launched", list as UITree?), back = "I should see \"Mugs\""
    #expect(findings([launch, ("I tap \"Red\"", item), ("I tap \"Back\"", list), (back, list)]) == [.made], "it was gone in between")
    #expect(findings([launch, ("I tap \"Red\"", item), ("I should not see \"Mugs\"", item)]) == [.made])
    #expect(findings([launch, ("I tap \"Red\"", item), ("I should see \"Red mug\"", item), ("I tap \"Buy\"", item), ("I should see \"Red mug\"", item), ("I should not see \"Mugs\"", item)])
            == [.made, .already, .already], "an earlier step made it true, not this one")
    #expect(findings([launch, ("I tap \"Red\"", item), ("the order is there [order]", item), ("the picture looks nice", item)]) == [.unknown, .unknown])
    #expect(findings([launch, ("I tap \"Red\"", item), ("the order is there [order]", item)], noticed: 2) == [.made], "the run without the last action knows better")
    #expect(findings([launch, ("I tap \"Red\"", nil), ("I tap \"Back\"", list), (back, list)]) == [.unknown], "a screen is missing")
    #expect(findings([("I tap \"Red\"", item), ("I should see \"Cart\"", item)]) == [.unknown], "no screen from before")
    #expect(findings([launch, ("I tap \"Cart\"", list), ("I should see \"••••\"", list)]) == [.unknown], "a secret isn't in the kept screens")
  }

  @Test func aTestThatFailsIsNotTriedFurther() async throws {
    let p = try await prove(["I should see \"Nonsense\""])
    #expect(!p.proven && p.error == nil && p.runDirs.count == 1)
    #expect(p.scenarios[0].canFail == .unknown && p.scenarios[0].detail.contains("Nonsense"))
  }

  @Test func aProofBelongsToTheFileAsItWas() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("proof-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let f = dir.appendingPathComponent("a.feature.md")
    try Data("one".utf8).write(to: f)
    var book = Bench.playbook(); book.path = f.path
    #expect(Prover.standing(of: book, workDir: dir) == .never)
    let ok = ScenarioProof(name: "s", passes: 2, runs: 2, canFail: .yes, detail: "", problems: [], learned: [])
    try Prover.keep(Proof(playbook: f.path, id: book.meta.id, platform: .ios, device: "d", at: Date(), sha256: Prover.hash(f.path)!, scenarios: [ok], runDirs: [], modelCalls: 0), workDir: dir)
    #expect(Prover.standing(of: book, workDir: dir) == .proven)
    try Data("two".utf8).write(to: f)
    #expect(Prover.standing(of: book, workDir: dir) == .changedSince)
  }
}
