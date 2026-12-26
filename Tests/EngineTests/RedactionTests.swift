import Testing
import UnderstudyCore
@testable import Engine

@Suite struct RedactionTests {
  @Test func credentialNames() {
    for key in ["passWord", "passCode", "passPhrase", "pin", "otp", "authToken", "apiKey", "userPIN", "OTPCode"] {
      #expect(TemplateData.namesASecret(key), "\(key)")
    }
  }

  @Test func contextAndPersistenceUseTheSameBoundary() async throws {
    let b = Bench(), spy = StubTree { _ in .act([PlannedAction(kind: .tap, label: "Login")]) }
    b.lanes.tree = spy
    var p = Bench.playbook(when: ["open login for abc432"], then: ["I should see \"input-email\""],
                           data: ["passWord": "abc432", "unused": "secret:private-name"])
    p.scenarios[0].name = "login abc432"
    p.scenarios[0].tags = ["abc432"]
    p.featureName = "abc432"
    p.meta.notes = "abc432 <unused> secret:private-name"
    let result = try await b.run(p)
    #expect(result.status == .passed)
    let ctx = try #require(spy.seen.first)
    #expect(ctx.meta.notes == "${passWord} ${unused} ${unused}")
    #expect(ctx.meta.data["unused"] == "${unused}")
    #expect(ctx.scenario == "login ${passWord}")
    #expect(b.memory.all.first?.scenario == ctx.scenario)
    for secret in ["abc432", "private-name"] {
      #expect(!String(describing: ctx).contains(secret))
      #expect(!b.everythingWritten().contains(secret))
    }
  }
}
