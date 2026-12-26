// Does a step tell the tester to do something, state an outcome, or both? English only, like the phrasebook.
// The engine relies on this to never act out an expected result, and the validator to notice scenarios without one.
import Foundation

public enum StepWording {
  private static let verbs = #"(?:tap|press|click|hit|select|choose|pick|toggle|switch|turn|open|close|dismiss|enter|type|write|fill|put|set|clear|swipe|long[- ]?press|long[- ]?tap|scroll|drag|launch|start|restart|go|navigate|submit|send|save|log|sign|add|remove|delete|search|upload|accept|wait|tick|uncheck|(?:check|confirm)(?!.*\b(?:that|if|whether|is|are|should|shows?|contains?|equals?|has|have)\b))"#
  private static let person = #"(?:i|we|you|they|he|she|the (?:user|tester)|user)"#
  private static let outcomeWords = #"\b(am|is|are|was|were|has|have|should|must|see|sees|shows?|shown|displayed|displays|visible|appears?|disappears?|vanish(es)?|contains?|expect|opens|closes|loads|starts|ends|stops|changes|updates|becomes|turns|goes|moves|works|succeeds|fails)\b"#

  private static func has(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
  }
  /// Quoted literals don't count as wording: `I tap "See all"` is not an assertion.
  public static func unquoted(_ t: String) -> String {
    t.replacingOccurrences(of: #""[^"]*""#, with: "\"\"", options: .regularExpression)
  }
  /// "I tap …", "the user opens …": somebody does something, anywhere in the sentence.
  private static func somebodyActs(_ t: String) -> Bool { has(t, #"\b\#(person)\s+(?:then |now |also |just |again )?\#(verbs)(?:s|es)?\b"#) }

  /// The step asks for an action. A bare verb only counts in a sentence without a predicate of its own, because
  /// "search results are listed" and "the menu opens" state an outcome.
  public static func instructs(_ text: String) -> Bool {
    let t = unquoted(text)
    return somebodyActs(t) || has(t, #"^\W*(?:(?:and|then|now|also|please)\s+)*\#(verbs)\b"#) && !has(t, outcomeWords)
  }

  /// The step asks for an action and also says what must be true after it: "I open the menu and the list is shown".
  public static func instructsAndStatesOutcome(_ text: String) -> Bool {
    guard instructs(text) else { return false }
    let t = unquoted(text)
    // "the alert should be closed when I tap on OK"
    if !has(t, #"^\W*(?:(?:and|then|now|also|please|if|when|once|after)\s+)*(?:\#(person)\s+|\#(verbs)\b)"#), has(t, outcomeWords) { return true }
    let clauses = t.replacingOccurrences(of: #"\b(?:and|so that|so|then|until|but)\b|[,;]"#, with: "\n", options: [.regularExpression, .caseInsensitive])
      .split(separator: "\n").map(String.init).dropFirst()
    return clauses.contains { !instructs($0) && has($0, outcomeWords) }
  }
}
