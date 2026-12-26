// Two kinds of plain statements the local model gets wrong far too often, settled from the elements when they can
// answer: counts ("3 items") and absences ("there is no error banner"). Nil means "can't tell".
import Foundation
import UnderstudyCore

enum ClaimCheck {
  static func run(_ statement: String, _ tree: UITree) -> Verdict? {
    let text = TextMatch.clean(statement)
    let shown = tree.elements.filter { ElementMatching.isOnScreen($0, tree) }
    return absence(text, shown) ?? count(text, shown)
  }

  private static func yes(_ r: String) -> Verdict { Verdict(passed: true, confidence: 1, reason: r) }
  private static func no(_ r: String) -> Verdict { Verdict(passed: false, confidence: 1, reason: r) }
  private static func words(_ e: UIElement) -> [String] { [e.label, e.value].compactMap { $0 }.filter { !$0.isEmpty } }

  private static func match(_ pattern: String, _ text: String) -> [String]? {
    guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
          let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: text).map { String(text[$0]) } ?? "" }
  }

  private static func absence(_ s: String, _ shown: [UIElement]) -> Verdict? {
    let pattern = #"^(?:there (?:is|are) no|there (?:isn't|aren't) (?:a|an|any)|i (?:should not|shouldn't|do not|don't|cannot|can't) see(?: (?:a|an|the|any))?|no)\s+(.+?)(?:\s+(?:is|are)\s+(?:shown|visible|displayed|present|on (?:the )?screen)|\s+on (?:the|this) screen)?\.?$"#
    guard let m = match(pattern, s) else { return nil }
    let what = m[1].replacingOccurrences(of: #"^["']|["']$|^(?:the )?(?:text|message|label) "#, with: "", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    guard what.count > 2 else { return nil }
    if let e = shown.first(where: { words($0).contains { TextMatch.contains($0, what) } }) { return no("\"\(what)\" is on screen (@\(e.ref))") }
    // Without quotes the words are a description, which not finding them says little about.
    return m[1].hasPrefix("\"") && m[1].hasSuffix("\"") && !shown.isEmpty ? yes("\"\(what)\" is not on screen") : nil
  }

  private static let numbers = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
  private static func number(_ w: String) -> Int? { Int(w) ?? numbers.firstIndex(of: w.lowercased()) }
  private static func singular(_ w: String) -> String {
    let w = w.lowercased()
    for (end, to) in [("ies", "y"), ("ches", "ch"), ("xes", "x"), ("s", "")] where w.hasSuffix(end) { return w.dropLast(end.count) + to }
    return w
  }

  private static func count(_ s: String, _ shown: [UIElement]) -> Verdict? {
    let n = #"(\d+|"# + numbers.joined(separator: "|") + ")"
    // A quoted text is a claim about that text, not about how many there are.
    guard !s.contains("\""), !ClaimEvidence.isNegated(s),
          let m = match(#"(?<![\d.,:$€£])\b"# + n + #"\s+((?:[a-z-]+\s+){0,2}?)([a-z]+s)\b"#, s), let want = number(m[1]) else { return nil }
    let noun = singular(m[3])
    let written = shown.flatMap(words).compactMap { t in match(#"\b"# + n + #"\s+(?:[a-z-]+\s+)?"# + NSRegularExpression.escapedPattern(for: noun) + #"(?:e?s)?\b"#, t) }
    let found = written.compactMap { number($0[1]) }
    if found.contains(want) { return yes("the screen says \(want) \(m[3])") }
    if let other = written.first { return no("expected \(want) \(m[3]), but the screen says \"\(other[0])\"") }
    // Controls that are all on screen at once can be counted. Rows and buttons can't: some are scrolled away or are chrome.
    let roles: Set<String>
    switch (noun, m[2].trimmingCharacters(in: .whitespaces).lowercased()) {
    case ("switch", ""): roles = ["switch"]
    case ("tab", ""): roles = ["tab"]
    case ("field", "input"), ("field", "text"), ("field", ""): roles = ["textField", "secureTextField"]
    default: return nil
    }
    let have = shown.filter { roles.contains($0.role) }.count
    guard have > 0 else { return nil }
    return have == want ? yes("\(have) \(m[3]) on screen") : no("expected \(want) \(m[3]), but \(have) are on screen")
  }
}
