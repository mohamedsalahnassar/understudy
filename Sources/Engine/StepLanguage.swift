// The few things the engine itself needs to know about a step's wording: guard rails around model answers.
import Foundation
import ModelKit
import PlaybookKit
import UnderstudyCore

enum StepLanguage {
  private static func has(_ text: String, _ pattern: String) -> Bool {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
  }
  private static func unquoted(_ t: String) -> String { StepWording.unquoted(t) }
  static func readsAsAssertion(_ text: String) -> Bool {
    has(unquoted(text), #"\b(should|must|see|sees|shown|shows|displayed|displays|visible|appears?|contains?|expect|verify|check that)\b"#)
  }
  static func readsAsState(_ text: String) -> Bool {
    readsAsAssertion(text) || has(unquoted(text), #"\b(am|is|are) (on|at|in|logged|signed|open|selected|enabled|disabled)\b"#)
  }
  /// Only describes an outcome ("a confirmation is shown", "the menu opens"): no action may be found for it.
  static func statesOutcomeOnly(_ text: String) -> Bool { !StepWording.instructs(text) }
  /// The quoted target of a tap. Nil when the step describes it in other words.
  static func namedTarget(_ text: String) -> String? {
    guard isPointable(text), typedText(text) == nil else { return nil }
    let quoted = text.components(separatedBy: "\"")
    return quoted.count == 3 && !quoted[1].isEmpty ? quoted[1] : nil
  }
  /// The control a step names in quotes, not counting the text it types: `I tap "Pay"`, `I enter "x" into the "email" field`.
  static func quotedTarget(_ text: String) -> String? {
    if let b = HeuristicDecider.beside(text) { return b.target }
    let parts = text.components(separatedBy: "\"")
    guard parts.count % 2 == 1 else { return nil }
    var quoted = stride(from: 1, to: parts.count, by: 2).map { parts[$0] }
    if let typed = typedText(text), let i = quoted.firstIndex(of: typed) { quoted.remove(at: i) }
    guard quoted.count == 1, !quoted[0].isEmpty, typedText(text) != nil || isPointable(text) else { return nil }
    return quoted[0]
  }
  /// Claims about looks, position or a state that many apps only draw (a tick, a selection). The UI tree can't tell for
  /// sure whether they still hold, so a judge has to look every time.
  static func dependsOnLooks(_ text: String) -> Bool {
    has(unquoted(text), #"\b(looks?|looking|colou?r(s|ed)?|red|green|blue|yellow|orange|purple|pink|gr[ae]y|black|white|dark|light|bright|bold|italic|icons?|images?|pictures?|photos?|logos?|avatar|layout|design|styled?|aligned|cent(er|re)(d|ed)?|overlap(s|ping)?|cut off|truncated|blurr(y|ed)|highlighted|top|bottom|left|right|above|below|under(neath)?|beside|next to|between|larger?|smaller?|bigger|size|symbols?|arrows?|badges?|check ?marks?|ticks?|stars?|charts?|graphs?|maps?|videos?|barcodes?|qr|spinn(er|ing)|loading|progress|animat(ed|ion|ing)|playing|paused|selected|checked|unchecked|ticked|expanded|collapsed|focus(s?ed)?|(turned|switched) (on|off)|crossed|strikethrough|faded|gr[ae]yed)\b"#)
  }
  /// Steps one screen point can carry out.
  static func isPointable(_ text: String) -> Bool {
    has(unquoted(text), #"\b(tap|press|click|select|choose|pick|toggle|open|close|dismiss|submit|confirm|accept|switch|navigate|go (back|to)|save|send)\b"#)
  }
  /// `I enter "v" into …` / `I fill "F" with "v"`: the text to type once the field has been found by sight.
  static func typedText(_ text: String) -> String? {
    for p in [#"\b(?:enter|type)\s+"([^"]*)""#, #"\bfill\b.*\bwith\s+"([^"]*)""#] {
      guard let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive) else { continue }
      let ns = text as NSString
      if let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) { return ns.substring(with: m.range(at: 1)) }
    }
    return nil
  }
}
