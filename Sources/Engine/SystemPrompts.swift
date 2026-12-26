// System prompts that no step met: left open by an earlier run, or come up after the last step. They survive a restart of the app.
import Foundation
import PlaybookKit
import UnderstudyCore

extension RunState {
  /// Answers open system prompts as the playbook says (known harmless ones are refused). `open` describes one that nothing
  /// says how to answer; it is left as it is. `waitMs`: how long to look out for one that isn't there yet.
  /// `limit`: how many may be answered; one that keeps coming back is not answered for ever.
  func clearSystemPrompts(waitMs: Double = 0, limit: Int = 3) async -> (closed: [Interruption], open: String?) {
    var closed: [Interruption] = []
    let end = Clock.monoMs() + waitMs
    func prompt(_ t: UITree) -> Popup? { Popup(t).flatMap { $0.isSystem ? $0 : nil } }
    while !Task.isCancelled {
      do {
        guard let seen = prompt(try await snapshot()) else {
          if Clock.monoMs() >= end { break }
          try await pause(); continue
        }
        // It may be one that was just answered and is still fading out.
        try await pause()
        let tree = try await snapshot()
        guard let popup = prompt(tree), popup.text == seen.text else { continue }
        guard case let .tap(button, action, rule) = popup.decision(interruptions, isCheck: false), closed.count < limit else {
          return (closed, "\"\(popup.text.prefix(160))\" (buttons: \(popup.buttons.map { "\"\($0.label ?? "")\"" }.joined(separator: ", "))). "
            + "Answer it on the device, or say under `\(InterruptionPolicy.key)` in the front-matter what to do with it")
        }
        closed.append(try await close(popup, button, action, rule: rule, on: tree))
      } catch let f as StepFailure where f.deviation == .unexpectedScreen { return (closed, f.message) } catch {
        log("warn", "could not look for open system prompts: \(error)")
        break
      }
    }
    return (closed, nil)
  }
}

/// A permission prompt as discovery sees it: it is refused, always. Nothing is ever granted while exploring, whatever is
/// asked for. Authored playbooks are not affected: they answer prompts as their front-matter says.
struct DiscoveryPrompt {
  let text: String
  /// The first words of the dialog.
  let title: String
  /// The button that refuses; nil when none clearly does, and then nothing on the prompt is touched.
  let refuse: UIElement?

  /// The Android apps that show the permission dialog.
  static let controllers: Set<String> = ["com.google.android.permissioncontroller", "com.android.permissioncontroller"]
  /// Never a button that could grant something.
  private static let refusals = ["don't allow", "ask app not to track", "don't track", "deny", "not now", "no thanks", "no, thanks",
                                 "later", "maybe later", "cancel", "never", "close", "dismiss", "no"]

  init?(_ tree: UITree) {
    let shown = tree.elements.compactMap { e in e.label.flatMap { $0.isEmpty || e.role == "button" ? nil : $0 } }
    if tree.platform == .android {
      // By identifier: the dialog's words are in the device's language.
      let ids = tree.elements.compactMap(\.identifier)
      guard ids.contains(where: { $0.hasPrefix("permission_allow") || $0.hasPrefix("permission_deny") || $0 == "permission_message" }) else { return nil }
      text = shown.joined(separator: " ")
      refuse = tree.elements.first { $0.identifier?.hasPrefix("permission_deny") == true && $0.enabled }
    } else {
      guard let popup = Popup(tree), popup.isSystem else { return nil }
      text = popup.text
      refuse = Self.refusals.lazy.compactMap { w in popup.buttons.first { $0.enabled && Popup.plain($0.label ?? "") == w } }.first
        ?? (Popup.plain(popup.text).contains(Popup.healthNotice) && popup.buttons.count == 1 ? popup.buttons.first : nil)
    }
    title = shown.first ?? text
  }
}
