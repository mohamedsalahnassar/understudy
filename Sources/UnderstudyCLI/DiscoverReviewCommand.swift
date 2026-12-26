import ArgumentParser
import Engine
import Foundation
import UnderstudyCore
import UnderstudyMCP

struct DiscoverReviewCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "review", abstract: "Decide about the cases an agent found: opens the review page and waits for Done.",
    discussion: "For when the agent that explored has stopped. Afterwards tell the agent to continue.")
  @OptionGroup var project: ProjectOptions
  @Argument(help: "The case set (default: the newest).") var set: String?
  @Flag(help: "Only print the address.") var noBrowser = false

  func run() async throws {
    setlinebuf(stdout)       // the address must be seen while it waits, also through a pipe
    guard let store = set.map({ CaseStore(project: project.root, id: $0) }) ?? CaseStore.latest(project: project.root), let cases = try? store.load() else {
      throw ValidationError("no explored cases in \(project.root.path)")
    }
    if cases.reviewedAt != nil { try store.change { $0.reviewedAt = nil } }
    let server = try ReviewServer(store)
    try await server.start()
    print("\(cases.app): \(cases.cases.count) cases\n\(server.url)\nWaiting for Done (Ctrl-C stops; what was decided is kept).")
    if !noBrowser { MCPHost.openInBrowser(server.url) }
    while try await !ReviewServer.waitForDone(store, seconds: 3600) {}
    try await Task.sleep(nanoseconds: 1_000_000_000)   // the page's last answer
    server.stop()
    print("Saved. Tell your agent to continue.")
  }
}
