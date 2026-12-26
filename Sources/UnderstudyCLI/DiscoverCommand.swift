// `understudy discover`: the questionnaire, the safety rules it makes, and the review of the cases an agent found.
import ArgumentParser
import Foundation
import UnderstudyCore

struct DiscoverCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "discover",
    abstract: "Before and after an agent explores your app: the questionnaire, the safety rules, and the review of the cases it found.",
    subcommands: [DiscoverInitCommand.self, DiscoverRulesCommand.self, DiscoverReviewCommand.self])
}
