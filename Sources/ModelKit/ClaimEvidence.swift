// The second signal for a local judge's "yes": what the elements and the text on the screenshot say by themselves.
// The local model passes about one in six false claims, so its yes alone is not enough.
import Foundation
import UnderstudyCore

public enum ClaimEvidence {
  /// Words that say nothing about what is on screen.
  private static let filler = Set(TargetCheck.words("""
    a an the is are was be been to of on in at it its this that these those there and or with for from as by you i my \
    should see shown visible displayed appears appear listed show contains contain has have screen page app no not \
    nothing without exactly only still any
    """))

  public static func quoted(_ statement: String) -> [String] {
    let parts = statement.replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
      .components(separatedBy: "\"")
    return stride(from: 1, to: parts.count, by: 2).map { parts[$0] }.filter { !$0.isEmpty }
  }

  /// Texts in single or double quotes.
  static func quotedIn(_ reason: String) -> [String] {
    guard let re = try? NSRegularExpression(pattern: #"'([^']{3,})'|"([^"]{3,})""#) else { return [] }
    let ns = reason as NSString
    return re.matches(in: reason, range: NSRange(location: 0, length: ns.length)).compactMap { m in
      let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
      return ns.substring(with: r)
    }.filter { !TargetCheck.words($0).isEmpty }
  }

  /// "no X", "should not see X", "X is not shown".
  public static func isNegated(_ statement: String) -> Bool {
    let bare = statement.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 0 }.map(\.element).joined(separator: " ")
    return bare.range(of: #"\b(no|not|without|nothing|never)\b|n't\b"#, options: [.regularExpression, .caseInsensitive]) != nil
  }

  private static func seen(_ tree: UITree, _ texts: [OCRText]) -> Set<String> {
    let elements = tree.elements.filter { ElementMatching.isOnScreen($0, tree) }
    let all = elements.flatMap { [$0.role, $0.label, $0.value, $0.identifier].compactMap { $0 } } + texts.map(\.text)
    return Set(all.flatMap { TargetCheck.words($0) })
  }

  /// Whether elements and text back the claim: what it names is there, or, for a "no X" claim, is not.
  /// `reason`: what the model said it saw. Texts it quotes that are really on screen back a yes as well.
  public static func supports(_ statement: String, tree: UITree, texts: [OCRText], reason: String = "") -> Bool {
    let shown = seen(tree, texts)
    if let held = relationHolds(statement, tree: tree, texts: texts) { return held }
    if !isNegated(statement), listed(reason, matches: statement, shown: shown) { return true }
    if !isNegated(statement) {
      let cited = quotedIn(reason)
      if !cited.isEmpty, cited.allSatisfy({ q in TargetCheck.words(q).allSatisfy(shown.contains) }) { return true }
    }
    let named = quoted(statement).map { TargetCheck.words($0) }.filter { !$0.isEmpty }
    if !named.isEmpty {
      let there = named.map { $0.allSatisfy(shown.contains) }
      return isNegated(statement) ? !there.contains(true) : !there.contains(false)
    }
    let words = TargetCheck.words(statement).filter { !filler.contains($0) }
    guard !words.isEmpty else { return false }
    let all = words.allSatisfy(shown.contains)
    return isNegated(statement) ? !all : all
  }

  // MARK: Position and counting

  private static let relations: [(pattern: String, holds: (Rect, Rect) -> Bool)] = [
    (#"\b(?:is|are)\s+(?:listed\s+|shown\s+|placed\s+|displayed\s+)?(?:directly\s+)?(?:above|over|higher than)\b"#, { $0.y + $0.height / 2 < $1.y + $1.height / 2 - 1 }),
    (#"\b(?:is|are)\s+(?:listed\s+|shown\s+|placed\s+|displayed\s+)?(?:directly\s+)?(?:below|under(?:neath)?|beneath|lower than)\b"#, { $0.y + $0.height / 2 > $1.y + $1.height / 2 + 1 }),
    (#"\b(?:is|are)\s+(?:placed\s+|shown\s+)?(?:directly\s+)?(?:to the left of|left of|before)\b"#, { $0.x + $0.width / 2 < $1.x + $1.width / 2 - 1 }),
    (#"\b(?:is|are)\s+(?:placed\s+|shown\s+)?(?:directly\s+)?(?:to the right of|right of|after)\b"#, { $0.x + $0.width / 2 > $1.x + $1.width / 2 + 1 }),
  ]

  /// "A" is above "B": where the elements and the text on the screenshot sit says it by itself. Nil when the claim isn't of
  /// that form, is negated, or one of the two can't be found. Both are looked for as text on screen.
  static func relationHolds(_ statement: String, tree: UITree, texts: [OCRText]) -> Bool? {
    let names = quoted(statement)
    guard names.count == 2, !isNegated(statement) else { return nil }
    let bare = statement.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 0 }.map(\.element).joined(separator: "\"\"")
    guard let relation = relations.first(where: { bare.range(of: $0.pattern, options: [.regularExpression, .caseInsensitive]) != nil }) else { return nil }
    func frames(_ name: String) -> [Rect] {
      let inTree = tree.elements.filter { ElementMatching.isOnScreen($0, tree) && [$0.label, $0.value].compactMap { $0 }.contains { TextMatch.contains($0, name) } }.map(\.frame)
      return inTree.isEmpty ? OCRAnchors.find(name, in: texts).map(\.frame) : inTree
    }
    let a = frames(names[0]), b = frames(names[1])
    guard !a.isEmpty, !b.isEmpty else { return nil }
    return a.contains { fa in b.contains { fb in relation.holds(fa, fb) } }
  }

  private static let numberWords = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]

  /// A count that the model backs by naming every one: "a list of six contacts: A, B, C, D, E and F", where those are
  /// as many as the claim says and all of them are on screen.
  static func listed(_ reason: String, matches statement: String, shown: Set<String>) -> Bool {
    let claim = statement.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    guard let want = claim.compactMap({ Int($0) ?? numberWords.firstIndex(of: $0).map { $0 + 1 } }).first, want >= 2,
          let colon = reason.firstIndex(of: ":") else { return false }
    var tail = String(reason[reason.index(after: colon)...])
    if let end = tail.range(of: #"\.\s+(?:There|The|All|No|Each|This|These|It|They)\b"#, options: .regularExpression) { tail = String(tail[..<end.lowerBound]) }
    tail = tail.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    let items = tail.replacingOccurrences(of: #",?\s+and\s+"#, with: ",", options: .regularExpression)
      .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    guard items.count == want else { return false }
    return items.allSatisfy { item in let w = TargetCheck.words(item); return !w.isEmpty && w.allSatisfy(shown.contains) }
  }

  /// A claim that a quoted text is on screen, when neither the elements nor the screenshot show it. Nil when that
  /// can't be said. It only ever rules a claim out: finding the text says nothing about where or what it is.
  public static func missingText(_ statement: String, tree: UITree, texts: [OCRText]) -> String? {
    guard !isNegated(statement), !texts.isEmpty else { return nil }
    let named = quoted(statement)
    // "either "A" or "B"" needs only one of them.
    guard !named.isEmpty, statement.range(of: #"\bor\b|\beither\b"#, options: [.regularExpression, .caseInsensitive]) == nil else { return nil }
    let inTree = tree.elements.flatMap { [$0.label, $0.value, $0.identifier].compactMap { $0 } }
    return named.first { q in !OCRAnchors.shows(q, in: texts) && !inTree.contains { TextMatch.contains($0, q) } }
  }
}

/// A local judge whose yes needs a second signal. Its no stands.
public struct CorroboratedJudge: AssertionJudge {
  let inner: AssertionJudge
  public init(_ inner: AssertionJudge) { self.inner = inner }
  public var name: String { inner.name }

  public func judge(_ assertion: Assertion, tree: UITree, screenshot: Screenshot?) async throws -> (Verdict, ModelUsage) {
    let (verdict, usage) = try await inner.judge(assertion, tree: tree, screenshot: screenshot)
    guard verdict.passed else { return (verdict, usage) }
    var texts: [OCRText] = []
    if let shot = screenshot, !shot.png.isEmpty {
      texts = (try? await Task.detached(priority: .userInitiated) { try OCRAnchors.recognize(shot) }.value) ?? []
    }
    if ClaimEvidence.supports(assertion.statement, tree: tree, texts: texts, reason: verdict.reason) { return (verdict, usage) }
    let no = "could not verify: the local model said yes, but the screen's elements and text don't back it up (\(verdict.reason))"
    return (Verdict(passed: false, confidence: 0.5, reason: no), usage)
  }
}
