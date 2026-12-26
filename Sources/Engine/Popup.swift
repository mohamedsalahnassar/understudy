// Pop-ups that get in the way: recognising one, telling whether a step is about it, and which button closes it.
//
// Both platforms report only the dialog's own window while one is open, so a pop-up is a screen that consists of a small
// box of texts and buttons. A sparse page can look the same. That is why a box that merely looks like a pop-up is never
// touched, and never fails a step by itself, unless the playbook says so.
import Foundation
import ModelKit
import PlaybookKit
import UnderstudyCore

struct Popup {
  let title: String
  let text: String                 // title and body
  let buttons: [UIElement]
  /// A permission prompt or another dialog of the operating system, not of the app.
  let isSystem: Bool

  /// The sheet that asks for Health data: a page of switches, drawn by the system over the app.
  static let healthSheet = "UIA.Health.AuthSheet"
  /// What the system says once Health access was refused. Its OK only closes it.
  static let healthNotice = "turn on health data categories later in the health app"

  init?(_ tree: UITree) {
    if tree.platform == .ios, tree.elements.contains(where: { $0.identifier?.hasPrefix(Self.healthSheet) == true }) {
      let said = tree.elements.filter { $0.role == "text" }.compactMap(\.label).filter { !$0.isEmpty }
      title = said.first ?? "Health Access"; text = said.prefix(6).joined(separator: " ")
      // Below the fold they are texts without a button around them.
      buttons = ["don't allow", "allow"].compactMap { w in tree.elements.first { ["button", "text"].contains($0.role) && Self.plain($0.label ?? "") == w } }
      isSystem = true
      return
    }
    let shown = tree.elements.filter { ElementResolver.isOnScreen($0, tree) && !(($0.label ?? "") + ($0.value ?? "")).isEmpty }
    let buttons = shown.filter { $0.role == "button" && $0.label?.isEmpty == false }
    let texts = shown.filter { $0.role != "button" }.compactMap { e in e.label.flatMap { $0.isEmpty ? nil : $0 } ?? e.value }
    guard (1...6).contains(buttons.count), let first = texts.first, shown.count <= 25 else { return nil }
    let ids = tree.elements.compactMap(\.identifier)
    let all = Self.plain(texts.joined(separator: " "))
    let knownPrompt = ids.contains { $0.hasPrefix("kTCC") || $0.contains("permission_allow") || $0.contains("permission_deny") || $0 == "permission_message" }
      || Self.systemPhrases.contains { all.range(of: $0, options: .regularExpression) != nil }
        && buttons.contains { Self.refusals.contains(Self.plain($0.label!)) || Self.consents.contains(Self.plain($0.label!)) }
      || all.contains(Self.healthNotice) && buttons.count == 1
    if !knownPrompt {
      let w = tree.screenSize.x, h = tree.screenSize.y
      let left = shown.map(\.frame.x).min()!, right = shown.map { $0.frame.x + $0.frame.width }.max()!
      let top = shown.map(\.frame.y).min()!, bottom = shown.map { $0.frame.y + $0.frame.height }.max()!
      guard left > w * 0.03, right < w * 0.97, bottom - top < h * 0.65, abs((top + bottom) / 2 - h / 2) < h * 0.15,
            !shown.contains(where: { ["textField", "secureTextField", "switch", "tab", "cell"].contains($0.role) }) else { return nil }
    }
    title = first; text = texts.joined(separator: " "); self.buttons = buttons; isSystem = knownPrompt
  }

  /// "the pop-up … is in the way", with what to write to have it handled.
  var inTheWay: String {
    "a pop-up is in the way: \"\(text.prefix(160))\" (buttons: \(buttons.map { "\"\($0.label ?? "")\"" }.joined(separator: ", "))). "
      + "If it is expected, add a step for it, or name it under `\(InterruptionPolicy.key)` in the front-matter"
  }

  /// The pop-up is what the check failed on, or may be, so it was left alone.
  var keptAsEvidence: String {
    "The app shows the pop-up \"\(text.prefix(160))\" (buttons: \(buttons.map { "\"\($0.label ?? "")\"" }.joined(separator: ", "))). "
      + "It was not closed, because what the app says counts for this check"
  }

  /// Whether closing this message of the app can't turn a failing check into a pass: the check was made with the message on
  /// screen, and its outcome there was only that the page behind can't be read.
  func mayClose(for a: Assertion, on tree: UITree) -> Bool {
    switch a.kind {
    case .freeform: return false            // only a judge could tell whether the message contradicts it
    case .notVisible: return DeterministicCheck.run(a, tree)?.passed == true
    case .visible, .textEquals, .textContains, .screen: return DeterministicCheck.run(a, tree)?.passed != true
    }
  }

  // MARK: Is the step about it?

  /// The step names one of its buttons, checks its text, or talks about a message: then it is no interruption.
  func isMeant(by step: PlaybookStep) -> Bool {
    let said = HeuristicDecider.beside(step.text).map { "I tap \"\($0.target)\"" } ?? step.text
    let quoted = said.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map { Self.plain($0.element) }.filter { !$0.isEmpty }
    let words = StepWording.unquoted(step.text)
    if words.range(of: #"\b(alerts?|pop-?ups?|dialogs?|dialogues?|messages?|prompts?|permissions?|confirmations?|confirm|notifications?|acknowledge|dismiss|close|allow|deny|decline|refuse|accept|go back|back (button|key))\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil { return true }
    let labels = buttons.map { Self.plain($0.label ?? "") }
    if quoted.contains(where: labels.contains) { return true }
    guard step.effectiveKeyword == .then else { return false }
    let all = Self.plain(text)
    // "I should see "Camera"" is about the app, also while the system asks for access to the camera.
    return quoted.contains { all.contains($0) && (!isSystem || $0.contains(" ")) }
  }

  // MARK: What to do

  enum Decision {
    case tap(UIElement, InterruptionPolicy.Action, rule: String)
    case fail
    case leave       // go on; the step may still be able to deal with it
  }

  /// `isCheck`: an expected outcome is being checked. Then the app's own messages are evidence, so they are only closed when
  /// the playbook names them; "dismiss everything" is not enough.
  func decision(_ policy: InterruptionPolicy, isCheck: Bool) -> Decision {
    let all = Self.plain(text)
    if let (name, action) = policy.named.filter({ all.contains(Self.plain($0.key)) }).max(by: { ($0.key.count, $1.key) < ($1.key.count, $0.key) }) {
      return answer(action, rule: "\(InterruptionPolicy.key): \"\(name)\"", anyOnlyButton: true)
    }
    if let action = policy.fallback {
      if action == .fail { return isSystem ? .fail : .leave }
      return isSystem || !isCheck ? answer(action, rule: "\(InterruptionPolicy.key) default", anyOnlyButton: false) : .leave
    }
    if Self.harmless.contains(where: { all.range(of: $0, options: .regularExpression) != nil }), let no = button(in: Self.refusals) {
      return .tap(no, .dismiss, rule: "known harmless pop-up")
    }
    return isSystem ? .fail : .leave
  }

  private func answer(_ action: InterruptionPolicy.Action, rule: String, anyOnlyButton: Bool) -> Decision {
    let only = buttons.count == 1 ? buttons[0] : nil
    let known = only.flatMap { o in (Self.refusals + Self.consents).contains(Self.plain(o.label ?? "")) ? o : nil }
    switch action {
    case .fail: return .fail
    case .dismiss: if let b = button(in: Self.refusals) ?? known ?? (anyOnlyButton ? only : nil) { return .tap(b, action, rule: rule) }
    case .accept: if let b = button(in: Self.consents) ?? buttons.first(where: { $0.identifier == "permission_allow_all_button" }) ?? known ?? (anyOnlyButton ? only : nil) { return .tap(b, action, rule: rule) }
    }
    return isSystem || anyOnlyButton ? .fail : .leave      // no button that clearly means it: don't guess
  }

  private func button(in wanted: [String]) -> UIElement? {
    wanted.lazy.compactMap { w in buttons.first { $0.enabled && Self.plain($0.label ?? "") == w } }.first
  }

  static func plain(_ s: String) -> String {
    s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  // English only, like the phrasebook. Other languages need a named entry, and only work if the pop-up has one button.
  static let refusals = ["don't allow", "ask app not to track", "don't track", "not now", "no thanks", "no, thanks", "later", "ask me later",
                         "remind me later", "maybe later", "cancel", "dismiss", "close", "skip", "deny", "never", "decline", "no"]
  static let consents = ["allow while using app", "while using the app", "allow full access", "allow", "allow once", "only this time", "continue",
                         "ok", "accept", "agree", "i agree", "got it", "yes", "open"]
  private static let systemPhrases = [#"would like to (access|use|send|find|add|track|connect|control|record)\b"#, #"^allow .+ to (use|access|track|send|take|record|find|make|read|view)\b"#,
                                      #"wants to use .+ to sign in"#, #"^software update\b"#, #"^save (this )?password\b"#,
                                      #"^open in .+\?$"#]   // iOS asks this before a custom URL scheme opens an app (Cancel, Open)
  /// Prompts that have nothing to do with what an app does, refused even if the playbook says nothing about pop-ups.
  private static let harmless = [#"would like to send you notifications"#, #"^allow .+ to send you notifications"#, #"^allow .+ to track\b"#,
                                 #"would like permission to track"#, #"^(enjoying|rate) .+"#, #"^software update\b"#, #"^save (this )?password\b"#]
}
