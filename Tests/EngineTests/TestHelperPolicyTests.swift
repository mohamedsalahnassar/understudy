// The iOS test helper is one of the engine's own children under an org policy.
import GovernanceKit
import Testing

@Suite struct IOSTestHelperPolicyTests {
  private let gate = PolicyEgressGate(policy: OrgPolicy(organisation: "Bank", issuedAt: .init(), modelPolicy: "offline", egressAllow: ["loopback"]))

  @Test func theReaderIsAllowedEvenUnderTheOfflineCap() {
    #expect(gate.decide(channel: .process, destination: PolicyEgressGate.testHelper, component: "DeviceKit.IOSTestHelper").decision == .allowed)
  }

  @Test func aToolSourceOfThatNameGetsNoSuchAllowance() {
    #expect(gate.decide(channel: .process, destination: PolicyEgressGate.testHelper, component: "ToolKit.script").decision == .blocked)
  }
}
