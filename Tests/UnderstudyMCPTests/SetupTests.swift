import Foundation
import Testing
@testable import UnderstudyCLI

private func folder() throws -> URL {
  let u = FileManager.default.temporaryDirectory.appendingPathComponent("setup-" + UUID().uuidString)
  try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
  return u
}
private func text(_ root: URL, _ p: String) throws -> String { try String(contentsOf: root.appendingPathComponent(p), encoding: .utf8) }

@Test func setupKeepsWhatElseIsInTheAgentsSettings() throws {
  let root = try folder()
  try FileManager.default.createDirectory(at: root.appendingPathComponent(".codex"), withIntermediateDirectories: true)
  try Data(#"{"mcpServers":{"other":{"command":"x"}},"more":1}"#.utf8).write(to: root.appendingPathComponent(".mcp.json"))
  try Data("model = \"m\"\n\n[mcp_servers.other]\ncommand = \"x\"\n".utf8).write(to: root.appendingPathComponent(".codex/config.toml"))
  let app = root.appendingPathComponent("build/My \"App\".app")
  for explore in [true, false] {
    // The second time without an app: the first one stays.
    let s = ProjectSetup(root: root, command: "understudy", app: explore ? app : nil, explore: explore)
    _ = try s.writeClaude(); _ = try s.writeCodex()
    let j = try JSONSerialization.jsonObject(with: Data(text(root, ".mcp.json").utf8)) as! [String: Any]
    let servers = j["mcpServers"] as! [String: Any], mine = servers["understudy"] as! [String: Any]
    #expect(j["more"] as? Int == 1 && servers["other"] != nil)
    #expect((mine["args"] as! [String]).contains("--explore") == explore)
    #expect((mine["env"] as? [String: String])?["UNDERSTUDY_APP_UNDER_TEST"] == "build/My \"App\".app")
    let t = try text(root, ".codex/config.toml")
    #expect(t.hasPrefix("model = \"m\"\n\n[mcp_servers.other]\ncommand = \"x\"\n\n[mcp_servers.understudy]\n"))
    #expect(t.components(separatedBy: "[mcp_servers.understudy]").count == 2)
    #expect(t.contains("\"--explore\"") == explore)
    #expect(t.contains(#"env = { UNDERSTUDY_APP_UNDER_TEST = "build/My \"App\".app" }"#))
  }
}

@Test func setupLeavesABrokenSettingsFileAlone() throws {
  let root = try folder()
  try Data("{ not json".utf8).write(to: root.appendingPathComponent(".mcp.json"))
  #expect(throws: (any Error).self) { try ProjectSetup(root: root, command: "u", app: nil, explore: false).writeClaude() }
  #expect(try text(root, ".mcp.json") == "{ not json")
}

@Test func setupRenewsItsOwnSkillsAndNoOthers() throws {
  let root = try folder(), source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../skills").standardizedFileURL
  let s = ProjectSetup(root: root, command: "u", app: nil, explore: false)
  let own = root.appendingPathComponent(".claude/skills/understudy-run")
  try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
  try Data("mine".utf8).write(to: own.appendingPathComponent("SKILL.md"))
  for _ in 0..<2 {
    let lines = try s.copySkills(from: source, into: ".claude/skills")
    #expect(lines.count == 3 && lines.filter { $0.hasPrefix("!") }.count == 1)
  }
  #expect(try text(root, ".claude/skills/understudy-run/SKILL.md") == "mine")
  #expect(try text(root, ".claude/skills/understudy-explore/SKILL.md").contains("name: understudy-explore"))
}
