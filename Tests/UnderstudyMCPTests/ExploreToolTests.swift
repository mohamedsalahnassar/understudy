import Engine
import Foundation
import Testing
import UnderstudyCore
@testable import UnderstudyMCP

private struct Pretend: DeviceProvider {
  func listDevices() async throws -> [DeviceInfo] { [SimulatedDevice.deviceInfo] }
  let device = SimulatedDevice()
  func driver(for deviceId: String) async throws -> DeviceDriver { device }
}

@Suite struct ExploreToolTests {
  @Test func offeredOnlyWhenAskedForAndPicturesAreNotRedacted() async throws {
    let p = try Project()
    func names(_ explore: Bool) -> Set<String> {
      Set(Toolbox(project: p.url, policies: [.offline], command: CommandLineTool(executable: URL(fileURLWithPath: "/usr/bin/true"), directory: p.url), explore: explore).tools.map(\.name))
    }
    #expect(names(true).subtracting(names(false)) == ["open_app", "do_steps", "look", "save_case", "review_cases", "write_playbook"])
    let wire = Wire()
    let shot = Tool(name: "shot", title: "", description: "", properties: [:], required: [], readOnly: true, destructive: false) { _, _ in ToolResult("aaaa", images: [Data([0x69, 0xa6, 0x9a])]) }
    let server = MCPServer(name: "t", title: "T", version: "1", instructions: "", tools: [shot], redact: { $0.replacingOccurrences(of: "aaaa", with: "••••") }, write: wire.write)
    server.receive(request(1, "tools/call", ["name": "shot", "arguments": [:]]))
    let content = try await wire.wait(for: 1)["result"]?["content"]?.array
    #expect(content?[0]["text"] == "••••" && content?[1]["data"] == "aaaa" && content?[1]["mimeType"] == "image/jpeg")
  }

  @Test func fromExploringToAPlaybookOnlyThroughAPerson() async throws {
    let p = try Project(), page = Opened()
    var t = EngineTiming(); t.assertWindowMs = 60; t.resolveWindowMs = 60; t.pollMs = 5; t.latePromptMs = 0; t.quietMs = 0
    let desk = ExploreDesk(project: p.url, provider: Pretend(), timing: t, openPage: page.add)
    let first = try await desk.open(app: "demo", platform: .ios, device: nil, fresh: false, picture: false)
    #expect(first.text.contains("named no journeys"))
    let done = try await desk.steps(["I tap the \"Login\" tab", "I enter \"a@b.co\" into the \"Email\" field", "I enter \"longenough\" into the \"Password\" field", "I tap \"button-LOGIN\""], picture: false)
    #expect(done.allWorked, "\(done.lines)")
    let new = ExploreDesk.NewCase(id: nil, title: "Log in", area: "Login", kind: "main", priority: 1, why: "w", expected: "logged in", doubts: [], steps: nil)
    await #expect(throws: UnderstudyError.self) { _ = try await desk.save(new) }            // no check yet
    _ = try await desk.steps(["I should see \"You are logged in!\""], picture: false)
    #expect(try await desk.save(new).hasPrefix("Saved as C1"))
    await #expect(throws: UnderstudyError.self) { _ = try await desk.write(case: "C1", steps: nil, notes: nil) }
    #expect(try await desk.review(summary: "s", wait: 0) { _, _, _ in }.contains("still deciding"))
    #expect(page.urls.count == 1)

    let store = CaseStore.latest(project: p.url)!
    _ = try store.apply(.init(id: "C1", decision: .approved))
    await #expect(throws: UnderstudyError.self) { _ = try await desk.write(case: "C1", steps: nil, notes: nil) }   // approved, but not Done
    try store.finishReview()
    #expect(try await desk.review(summary: nil, wait: 0) { _, _, _ in }.contains("C1 APPROVED"))
    let out = try await desk.write(case: "C1", steps: nil, notes: "n")
    #expect(out.contains("Replay passed"), "\(out)")
    let lost = try await desk.write(case: "C1", steps: ["I tap the \"Login\" tab", "I should see \"button-LOGIN\""], notes: nil)
    #expect(lost.contains("Checks the person approved that this playbook does not have"))
    #expect(try store.load().cases[0].result != nil)
  }
}

private final class Opened: @unchecked Sendable {
  private let lock = NSLock(); private var all: [String] = []
  var urls: [String] { lock.withLock { all } }
  func add(_ u: String) { lock.withLock { all.append(u) } }
}
