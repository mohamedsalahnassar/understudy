import Foundation
import Testing
import UnderstudyCore
@testable import Engine

private struct ImageJudge: AssertionJudge {
  let name = "image-spy"
  let expected: Bool
  func judge(_ a: Assertion, tree: UITree, screenshot: Screenshot?) async throws -> (Verdict, ModelUsage) {
    #expect((screenshot != nil) == expected)
    return (Verdict(passed: true, reason: "checked"), ModelUsage(provider: name, lane: .judge, latencyMs: 1))
  }
}

@Suite struct ImagePolicyTests {
  @Test(arguments: [true, false]) func sensitiveJudgeAndEvidence(optIn: Bool) async throws {
    for (id, key) in [("input-password", "plain"), ("input-email", "passCode")] {
      let b = Bench()
      b.lanes.judge = ImageJudge(expected: optIn)
      let p = Bench.playbook(when: ["I tap \"Login\"", "I enter \"<\(key)>\" into the \"\(id)\" field"],
                             then: ["the form should look complete"], data: [key: "dummy123"])
      let r = try await b.run(p) { $0.captureEvidence = false; $0.allowSensitiveScreenshots = optIn }
      #expect(r.status == .passed && r.modelCalls == 1)
      #expect(!FileManager.default.fileExists(atPath: b.dir(r).appendingPathComponent("steps").path))
    }
  }

  @Test func sensitiveVisionIsSkipped() async throws {
    let b = Bench()
    b.lanes.vision = StubVision(point: nil)
    let r = try await b.run(Bench.playbook(when: Array(Bench.login.prefix(4)) + ["I tap the person icon at the bottom"]))
    #expect(r.modelCalls == 0)
    #expect(r.scenarios[0].steps[4].message?.contains("vision skipped") == true)
  }
}
