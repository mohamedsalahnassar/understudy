// `prove`, for each check instead of the last one: was it true already before the steps in front of it? Then it says nothing about them.
// Answered from the screens a passing run went through, with the code that judges a check on the device, so it costs no run.
import Foundation
import ModelKit
import UnderstudyCore

public struct CheckProof: Codable, Equatable, Sendable {
  public enum Finding: String, Codable, Sendable {
    /// Not true before; a step in front of it made it true.
    case made
    /// True on every screen since the check before it.
    case already
    /// Nothing is done before it, so it is about where the test begins.
    case start
    /// `I should not see` a text that no screen showed: it notices only if the text turns up.
    case absent
    /// Not to be told from the screens: a check of the backend, or free wording.
    case unknown
  }
  public var line: Int, text: String
  public var finding: Finding
  /// For `already`: the first step it says nothing about.
  public var since: String?
}

enum CheckProofs {
  /// `after`: the screen each step ended on. `noticed`: the check that failed when the last action was left out.
  static func of(_ steps: [(text: String, line: Int)], after: [UITree?], noticed: Int?) -> [CheckProof] {
    let isCheck = steps.map { Prover.isCheck($0.text) }, isLaunch = steps.map { Prover.isLaunch($0.text) }
    return steps.indices.filter { isCheck[$0] }.map { i in
      var p = CheckProof(line: steps[i].line, text: steps[i].text, finding: .unknown)
      // Checks that stand together are all about the steps in front of the first one.
      guard let last = steps[..<i].indices.last(where: { !isCheck[$0] }), !isLaunch[last] else { p.finding = .start; return p }
      if i == noticed { p.finding = .made; return p }
      let first = steps[..<last].indices.last { isCheck[$0] || isLaunch[$0] }.map { $0 + 1 } ?? 0
      guard !p.text.contains(TemplateData.mask), let a = ControlStep.assertion(p.text), holds(a, after[i]) == true else { return p }
      // A test that doesn't begin with the launch has no screen from before its first step.
      let before = max(first - 1, 0)..<last, seen = before.map { holds(a, after[$0]) }
      if seen.contains(false) { p.finding = .made; return p }
      guard !seen.isEmpty, !seen.contains(nil) else { return p }
      if a.kind == .notVisible, after[..<i].allSatisfy({ holds(a, $0) != false }) { p.finding = .absent } else {
        p.finding = .already; p.since = steps[before.lowerBound + 1].text
      }
      return p
    }
  }

  private static func holds(_ a: Assertion, _ t: UITree?) -> Bool? { t.flatMap { DeterministicCheck.run(a, $0)?.passed } }
}
