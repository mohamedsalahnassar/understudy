import ArgumentParser
import DeviceKit
import Engine
import Foundation
import UnderstudyCore
import UnderstudyMCP

struct MCPCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "mcp", abstract: "Serve playbooks to coding agents (Model Context Protocol, stdio).",
    discussion: "Started by the agent's program, not by hand. Files outside the project folder are refused.")
  @OptionGroup var project: ProjectOptions
  @Flag(help: "Let the agent ask for the policies frontier and auto, which can send screenshots to OpenAI or Anthropic.") var allowFrontier = false
  @Flag(help: "Let the agent explore an app itself and propose tests. What is on the app's screens then goes to the agent's model.") var explore = false
  @Flag(help: "With --explore: don't open the review page in the browser; the agent gets its address.") var noBrowser = false

  func run() async throws {
    // Standard output belongs to the protocol. Anything else that prints goes to standard error.
    let wire = FileHandle(fileDescriptor: dup(STDOUT_FILENO), closeOnDealloc: true)
    dup2(STDERR_FILENO, STDOUT_FILENO)
    signal(SIGPIPE, SIG_IGN)

    let root = project.root
    var isFolder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isFolder), isFolder.boolValue else {
      throw ValidationError("--project: \(root.path) is not a folder")
    }
    let host = MCPHost(project: root.path, allowFrontier: allowFrontier, explore: explore, noBrowser: noBrowser)
    let me = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()

    // The input ends, or a client that is in a hurry sends a signal: both stop a run that is going on.
    let (lines, feed) = AsyncStream.makeStream(of: String.self)
    Thread.detachNewThread {
      while let l = readLine() { feed.yield(l) }
      feed.finish()
    }
    let signals = [SIGINT, SIGTERM].map { s in
      signal(s, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: s, queue: .global())
      source.setEventHandler { feed.finish() }
      source.resume()
      return source
    }
    try await host.serve(cli: me, lines: lines, write: { try? wire.write(contentsOf: $0) })
    withExtendedLifetime(signals) {}
    Foundation.exit(0)                    // the reading thread may still sit in readLine()
  }
}
