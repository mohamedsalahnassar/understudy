// How text read off a screen is compared and judged, in one place for the judge, replay and exploring.
import Foundation

public enum ScreenText {
  /// The special spaces apps put between a number and its unit (no-break, narrow no-break, figure, thin) as plain ones.
  public static func spaces(_ s: String) -> String {
    guard s.unicodeScalars.contains(where: special.contains) else { return s }
    return String(String.UnicodeScalarView(s.unicodeScalars.map { special.contains($0) ? " " : $0 }))
  }
  private static let special: Set<Unicode.Scalar> = ["\u{00A0}", "\u{202F}", "\u{2007}", "\u{2009}"]

  /// A clock time written with a colon: "15:27", "3:27 PM".
  public static let clockPattern = "(?<![\\p{L}\\p{N}:])(?:[01]?\\d|2[0-3]):[0-5]\\d(?::[0-5]\\d)?(?![\\p{N}:])(?:\\s?(?:[AaPp]\\.?[Mm]\\.?)(?![\\p{L}]))?"

  public static func hasClockTime(_ s: String) -> Bool { spaces(s).range(of: clockPattern, options: .regularExpression) != nil }

  /// A span that changes as time passes: "8 days to go", "2 min ago", "in 3 hours", "0.12 a day for 8 days". A plain
  /// length ("Run 30 min") is not one.
  private static let spanPattern: String = {
    let unit = #"\d+\s?(?:s|m|h|d|w|sec|min|hr|second|minute|hour|day|week|month)s?"#
    return #"(?<![\p{L}\p{N}])(?:"# + unit + #"\s(?:to go|left|ago|remaining|overdue)|(?:in|for)\s"# + unit + #")(?![\p{L}\p{N}])"#
  }()
  public static func hasSpan(_ s: String) -> Bool {
    spaces(s).range(of: spanPattern, options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// The name with its clock times left out, or nil when it holds none or nothing with a letter is left. Discovery
  /// writes this for a row named with the time it was made; replay matches it against whole labels, never a part.
  public static func withoutClock(_ s: String) -> String? {
    guard hasClockTime(s) else { return nil }
    let out = spaces(s).replacingOccurrences(of: clockPattern, with: " ", options: .regularExpression)
      .split(whereSeparator: \.isWhitespace).joined(separator: " ").replacingOccurrences(of: " ,", with: ",")
      .trimmingCharacters(in: CharacterSet(charactersIn: " ,;:·•|-–—"))
    return out.contains(where: \.isLetter) ? out : nil
  }
}
