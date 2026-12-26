// Steps around a step: do it a number of times, do it until something shows, do it only if something shows.
// The step inside is an ordinary action and goes through the ordinary lanes; only the counting is new. No model decides any of this.
import Foundation
import UnderstudyCore

public enum ControlStep: Equatable, Sendable {
  /// `I tap "+" 3 times`
  case times(String, Int)
  /// `I scroll down until I see "X"`, `…, at most 40 times`
  case until(String, goal: String, limit: Int)
  /// `if I see "X", I tap "Y"`
  case onlyIf(condition: String, then: String)

  public static let mostTimes = 100
  static let defaultLimit = 20

  /// Nil when the step is not one of these, or when the step inside is not an action the phrasebook knows.
  public static func parse(_ text: String) -> ControlStep? {
    let s = StepParser.normalise(text), see = #"I (?:do not |don't |should |should not )?see "[^"]+""#
    if let g = groups(s, "if (\(see)),? (?:then )?(.+)"), isAction(g[1]) { return .onlyIf(condition: g[0], then: g[1]) }
    if let g = groups(s, "(.+?),? until (\(see))(?:,? at most (\\d{1,3}) times)?"), isAction(g[0]) {
      let n = Int(g[2]) ?? defaultLimit
      return (1...mostTimes).contains(n) ? .until(g[0], goal: g[1], limit: n) : nil
    }
    if let g = groups(s, "(.+?) (?:(\\d{1,3}) times|(twice))"), isAction(g[0]) {
      let n = g[2].isEmpty ? Int(g[1]) ?? 0 : 2
      return (1...mostTimes).contains(n) ? .times(g[0], n) : nil
    }
    return nil
  }

  /// Something to do, not to check, and not a launch: that would start the app over in every round.
  private static func isAction(_ s: String) -> Bool {
    switch StepParser.parse(s) { case nil, .check?, .launch?: return false; default: return true }
  }

  private static func groups(_ s: String, _ pattern: String) -> [String]? {
    guard let re = try? NSRegularExpression(pattern: "^(?:\(pattern))$", options: .caseInsensitive) else { return nil }
    let ns = s as NSString
    guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
    return (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
  }

  /// `I see "X"` as a check. Nil only for a wording `parse` would not have accepted.
  public static func assertion(_ condition: String) -> Assertion? {
    guard case let .check(kind, target, expected)? = StepParser.parse(condition) else { return nil }
    return Assertion(kind: kind, target: target, expected: expected, statement: condition)
  }
}
