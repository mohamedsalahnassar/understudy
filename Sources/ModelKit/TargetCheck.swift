// Does what a small model picked have anything to do with the step? The local models nearly always pick something, also when
// the target isn't on screen, and then it is a neighbour. A pick whose name has no word in common with the step is not
// trusted. English only, like the phrasebook.
import Foundation

public enum TargetCheck {
  /// `name`: the label and identifier of the picked element. True when there is no name to compare.
  public static func fits(step: String, name: String) -> Bool {
    let asked = Set(words(step)), named = Set(words(name))
    guard !named.isEmpty else { return true }
    let telling = named.subtracting(generic).subtracting(weak)
    if !asked.isDisjoint(with: telling.isEmpty ? named : telling) { return true }
    return synonyms.contains { !$0.isDisjoint(with: asked) && !$0.isDisjoint(with: named) }
  }

  /// The step without the text it types: `I enter "email me" into the "Name" field` is not about an email field.
  static func withoutTypedText(_ step: String, _ typed: String) -> String {
    typed.isEmpty ? step : step.range(of: typed).map { step.replacingCharacters(in: $0, with: " ") } ?? step
  }

  static func words(_ s: String) -> [String] {
    var t = s.replacingOccurrences(of: "\u{2019}", with: "'")
      .replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
    t = t.replacingOccurrences(of: #"\b(log|sign)[ -](in|out)\b"#, with: "$1$2", options: .regularExpression)
      .replacingOccurrences(of: "n't", with: "nt")
    return t.split { !$0.isLetter && !$0.isNumber }.map { stem(String($0)) }
  }

  /// Enough to make "shortcuts" and "shortcut", or "pairing" and "pair", the same word.
  private static func stem(_ w: String) -> String {
    for end in ["ings", "ing", "ies", "es", "s", "ed"] where w.hasSuffix(end) && w.count - end.count >= 4 {
      return w.dropLast(end.count) + (end == "ies" ? "y" : "")
    }
    return w
  }

  private static func set(_ s: String) -> Set<String> { Set(s.split(separator: " ").map { stem(String($0)) }) }
  private static let generic = set("""
    a an the to of on in into at for from with and or i we you my me this that it is are be using use please then now go open show \
    tap press click select choose switch change get start view see put enter type fill write set about what s \
    screen page tab bar button row field box input menu list link icon option section app text image cell
    """)
  /// These fit too many things to prove anything, unless the element is called just that ("More").
  private static let weak = set("new all more main add other next first last")
  private static let synonyms = ["back return previous up", "deny decline refuse reject dont don disallow", "past proceed continue next skip",
                                 "dismiss close cancel x ok done", "confirm accept agree acknowledge approve ok yes", "submit send login signin confirm", "email mail username user",
                                 "password passcode pin", "phone mobile telephone", "search find magnifying", "basket cart bag",
                                 "delete remove trash bin", "settings preferences", "help support", "logout signout"].map(set)
}
