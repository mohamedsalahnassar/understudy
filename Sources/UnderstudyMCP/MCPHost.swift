// The server put together.
import Engine
import Foundation
import UnderstudyCore

public struct MCPHost: Sendable {
  /// What the user allowed when starting the server.
  public var project: String
  public var allowFrontier: Bool
  public var explore: Bool
  public var noBrowser: Bool
  public init(project: String, allowFrontier: Bool, explore: Bool, noBrowser: Bool) {
    self.project = project; self.allowFrontier = allowFrontier; self.explore = explore; self.noBrowser = noBrowser
  }

  /// The review page itself, not a file: only then can it save.
  public static let openInBrowser: @Sendable (String) -> Void = { url in _ = Shell.run("/usr/bin/open", [url]) }

  /// Serves until the lines end. `cli`: the command line that runs playbooks and imports.
  public func serve(cli: URL, lines: AsyncStream<String>, write: @escaping @Sendable (Data) -> Void) async throws {
    let root = URL(fileURLWithPath: project), quiet = noBrowser
    let box = Toolbox(project: root, policies: allowFrontier ? ModelPolicy.allCases : [.offline, .local],
                      command: CommandLineTool(executable: cli, directory: root),
                      explore: explore, openPage: { if !quiet { Self.openInBrowser($0) } })
    // Results are masked already; this is for text that never went through a run. Very short values would mask ordinary text.
    let secrets = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix(SecretResolver.envPrefix) }.values.filter { $0.count >= 3 }.sorted { $0.count > $1.count }
    let server = MCPServer(
      name: Brand.cliName, title: Brand.productName, version: Brand.version, instructions: Toolbox.instructions + (explore ? Toolbox.exploreInstructions : ""), tools: box.tools,
      redact: { text in secrets.reduce(text) { $0.replacingOccurrences(of: $1, with: "••••") } },
      write: { write($0 + [0x0A]) })
    try await server.serve(lines)
  }
}
