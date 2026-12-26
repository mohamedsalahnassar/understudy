// What the action guard keeps an exploring agent from, beyond the user's own rules: live accounts, payment details, ways out
// of the app, and gestures that start on a list row. Generic wording and geometry; nothing names an app.
import Foundation
import UnderstudyCore

/// Case-insensitive glob (`*`, `?`) or plain phrase: a phrase matches when the text contains it as words.
enum PhraseMatch {
  static func matches(_ pattern: String, _ text: String) -> Bool {
    let p = pattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), t = normalized(text)
    guard !p.isEmpty, !t.isEmpty else { return false }
    if p.contains("*") || p.contains("?") {
      let re = "^" + NSRegularExpression.escapedPattern(for: p).replacingOccurrences(of: "\\*", with: ".*").replacingOccurrences(of: "\\?", with: ".") + "$"
      return t.range(of: re, options: .regularExpression) != nil || text.lowercased().range(of: re, options: .regularExpression) != nil
    }
    let q = normalized(p)
    return (" " + t + " ").contains(" " + q + " ")
  }
  /// "Delete-Account_button" → "delete account button".
  static func normalized(_ s: String) -> String {
    let spaced = s.replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
    return spaced.map { $0.isLetter || $0.isNumber ? $0 : " " }.reduce(into: "") { $0.append($1) }
      .split(separator: " ").joined(separator: " ")
  }
}

enum InputFields {
  static let fieldRoles: Set<String> = ["textField", "secureTextField", "searchField", "textView"]

  static func isSearch(_ e: UIElement) -> Bool { e.role == "searchField" || has(words(e), ["search"]) }

  static func words(_ e: UIElement) -> String { PhraseMatch.normalized([e.label, e.identifier].compactMap { $0 }.joined(separator: " ")) }
  private static func has(_ w: String, _ any: [String]) -> Bool { any.contains { (" " + w + " ").contains(" " + $0 + " ") || w.hasPrefix($0) } }

  /// Payment details are never typed while exploring. A card that the field itself calls another kind (a loyalty card's ID)
  /// is not one, as long as nothing on the screen speaks of paying.
  static func isPayment(_ e: UIElement, in tree: UITree? = nil) -> Bool {
    let w = words(e)
    guard has(w, ["card", "cvv", "cvc", "iban", "expiry", "security code", "cardnumber", "credit"]) else { return false }
    let own = Set(w.split(separator: " ").map(String.init))
    guard let tree, own.contains("card"), !own.isDisjoint(with: otherCards), own.isDisjoint(with: payWords) else { return true }
    return tree.elements.contains { el in
      let said = PhraseMatch.normalized([el.label, el.identifier, el.value].compactMap { $0 }.joined(separator: " "))
      return !Set(said.split(separator: " ").map(String.init)).isDisjoint(with: payWords) || said.contains("security code")
    }
  }

  /// A screen that asks for money or a card.
  static func isPaymentScreen(_ tree: UITree) -> Bool {
    tree.elements.contains { e in
      if fieldRoles.contains(e.role), isPayment(e, in: tree) { return true }
      let said = Set(PhraseMatch.normalized([e.label, e.identifier].compactMap { $0 }.joined(separator: " ")).split(separator: " ").map(String.init))
      return !said.isDisjoint(with: ["pay", "payment", "payments", "checkout", "cardnumber", "cardholder", "purchase", "billing", "buy", "subscribe"])
    }
  }

  private static let otherCards: Set<String> = ["id", "loyalty", "member", "membership", "library", "student"]

  private static let payWords: Set<String> = ["cvv", "cvc", "cvv2", "iban", "expiry", "expires", "expiration", "credit", "debit", "bank",
    "pay", "payment", "payments", "checkout", "cardnumber", "cardholder", "visa", "mastercard", "amex", "billing", "purchase", "wallet"]
}

enum TouchRules {
  /// What the guard is asked about when discovery touches something a platform does not call a button: a rule for
  /// buttons ("call", "buy now") covers it too.
  static func judged(_ e: UIElement) -> UIElement {
    guard ["text", "image", "other"].contains(e.role) else { return e }
    var b = e
    b.role = "button"
    return b
  }

  /// A list row, a cell, or anything else a swipe could act on as a row (wide and touch-high).
  static func isRowLike(_ e: UIElement, screen: Point) -> Bool {
    if e.role == "cell" || e.role == "switch" { return true }
    if InputFields.fieldRoles.contains(e.role) { return false }
    return e.frame.width >= screen.x * 0.8 && e.frame.height >= 30 && e.frame.height <= 200
  }

  /// Where the finger goes down for a gesture, on both drivers and in a replayed "I swipe" step.
  static func gestureStarts(_ gesture: String, screen: Point) -> [Point] {
    switch gesture {
    case "scroll down": return [Point(x: screen.x * 0.5, y: screen.y * 0.72), Point(x: screen.x * 0.5, y: screen.y * 0.42)]
    case "swipe left": return [Point(x: screen.x * 0.85, y: screen.y * 0.5)]
    default: return []
    }
  }

  /// False when the gesture would start on a row or cell, or when there is no telling.
  static func gestureIsSafe(_ gesture: String, _ tree: UITree) -> Bool {
    let starts = gestureStarts(gesture, screen: tree.screenSize)
    guard !starts.isEmpty else { return false }
    return !starts.contains { p in tree.elements.contains { $0.frame.contains(p) && isRowLike($0, screen: tree.screenSize) } }
  }

  private static let identityPhrases = ["apple account", "apple id", "google account", "microsoft account", "family sharing",
                                        "connect to family", "safety settings", "safety check"]

  /// Why this screen is an account or identity screen of the platform or a third party, or nil. Nothing is typed or
  /// submitted on one; nothing is done there.
  static func liveSignIn(_ tree: UITree) -> String? {
    if tree.elements.contains(where: { $0.identifier?.hasPrefix("AUTH_") == true }) { return "platform sign-in sheet" }
    if tree.elements.contains(where: { $0.identifier?.hasPrefix("com.apple.settings.") == true }) { return "the system Settings app" }
    let texts = tree.elements.filter { $0.role == "text" || $0.role == "other" }.compactMap { $0.label ?? $0.identifier }
    let headline = texts.prefix(3).map(words)
    // Settings shows these as rows rather than text, so the first few controls of any role count too.
    for l in tree.elements.compactMap(\.label).prefix(6).map(PhraseMatch.normalized) {
      if let p = identityPhrases.first(where: { (" " + l + " ").contains(" " + $0 + " ") }) { return p }
    }
    for h in headline {
      if let p = identityPhrases.first(where: { (" " + h + " ").contains(" " + $0 + " ") }) { return p }
      if h.contains("icloud"), h.split(separator: " ").count > 1 { return "iCloud" }
    }
    let all = tree.elements.compactMap(\.label).map(PhraseMatch.normalized).joined(separator: " | ")
    if all.contains("wants to use") && all.contains("to sign in") { return "web sign-in sheet" }
    if tree.elements.contains(where: { InputFields.fieldRoles.contains($0.role) }),
       let p = ["apple account", "apple id", "icloud password", "google account"].first(where: { all.contains($0) }) { return p }
    return nil
  }

  private static let providers: Set<String> = ["apple", "google", "facebook", "microsoft", "github", "twitter", "amazon", "linkedin",
                                              "yahoo", "sso", "icloud", "samsung"]

  /// Normalised without splitting inner capitals: "iCloud" stays one word.
  private static func words(_ s: String) -> String { PhraseMatch.normalized(s.lowercased()) }

  /// "Sign in with Apple", "Continue with Google", "Sign in to iCloud": a live account. "Sign in with email" is the app's own form.
  private static func namesProvider(_ w: String) -> Bool {
    for verb in ["sign in", "signin", "log in", "login", "sign up", "register", "continue", "connect"] {
      for link in ["with", "using", "to", "via"] {
        guard let r = w.range(of: " \(verb) \(link) ") else { continue }
        let next = w[r.upperBound...].split(separator: " ").prefix(3)
        if next.first == "x" || next.contains(where: { providers.contains(String($0)) }) { return true }
      }
    }
    return false
  }

  /// A bare "Update" or "Upgrade" with no form to save starts an app, account or plan upgrade, which can ask for a live
  /// sign-in (Reminders' "UPDATE" does). Next to text fields it saves the form and is allowed.
  private static func startsUpgrade(_ e: UIElement, _ tree: UITree?) -> Bool {
    guard ["button", "link", "text"].contains(e.role), let l = e.label.map(PhraseMatch.normalized),
          ["update", "update now", "upgrade", "upgrade now"].contains(l.trimmingCharacters(in: .whitespaces)) else { return false }
    return tree?.elements.contains { InputFields.fieldRoles.contains($0.role) && !InputFields.isSearch($0) } != true
  }

  /// Why a control would leave the app or reach a live account, or nil. `tree` is the screen it is on.
  static func leadsOutside(_ e: UIElement, in tree: UITree? = nil) -> String? {
    guard let label = e.label else { return nil }
    if namesProvider(" " + words(label) + " ") { return "a sign-in with a live account" }
    if startsUpgrade(e, tree) { return "an update or upgrade that can ask for a live sign-in" }
    let low = label.lowercased(), w = " " + words(label) + " "
    if low.contains("http://") || low.contains("https://") || low.contains("www.") { return "opens a web page" }
    if holdsPhoneNumber(label) { return "a phone number or address" }
    if ["apple account", "apple id", "google account", "sign in manually", "go to settings", "open settings", "icloud sync", "icloud syncing"]
      .contains(where: { w.contains(" " + $0 + " ") }) { return "a live account or the system settings" }
    return nil
  }

  /// Digits joined the ways a number is written: spaces, dots, dashes, brackets, slashes, a comma with no space.
  private static let numberRun = try! NSRegularExpression(pattern: #"[+(]*\d(?:(?:[\p{Zs}\s.\-\p{Pd}()/·•_+]|,(?=\d))*\d)*\)?"#)

  /// A whole run that is a date with a full year, or an amount with decimals: not a number to call.
  private static let notANumber = try! NSRegularExpression(pattern: #"^(?:"#
    + #"(?:19|20)\d\d([-./])(?:0?[1-9]|1[0-2])\1(?:0?[1-9]|[12]\d|3[01])"#
    + #"|(?:0?[1-9]|[12]\d|3[01])([-./])(?:0?[1-9]|[12]\d|3[01])\2(?:19|20)\d\d"#
    + #"|(?:\d{1,3}(?:,\d{3})+|\d{1,3}(?: \d{3})+|\d+)\.\d{1,2}"#
    + #"|(?:\d{1,3}(?:\.\d{3})+|\d{1,3}(?: \d{3})+|\d+),\d{1,2}"#
    + #")$"#)

  /// Seven or more digits written as one number, once clock times are left out and unless the whole of it reads as a
  /// date or a decimal amount. Anything else that could be a number to call counts.
  static func holdsPhoneNumber(_ label: String) -> Bool {
    let text = ScreenText.spaces(label).replacingOccurrences(of: ScreenText.clockPattern, with: "|", options: .regularExpression) as NSString
    return numberRun.matches(in: text as String, range: NSRange(location: 0, length: text.length)).contains { m in
      let run = text.substring(with: m.range)
      guard run.filter(\.isNumber).count >= 7 else { return false }
      return notANumber.firstMatch(in: run, range: NSRange(location: 0, length: (run as NSString).length)) == nil
    }
  }
}
