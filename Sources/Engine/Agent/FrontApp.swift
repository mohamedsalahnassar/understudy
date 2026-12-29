// Things on screen that are not the app. A permission prompt is refused, unless the questionnaire allows its kind and it is
// certainly the system's own for the app under test; it is never guessed at. Another app in front is noticed.
import Foundation
import UnderstudyCore

/// How long to wait for a screen to come to rest.
public struct Pace: Sendable {
  public var quietMs: Int, timeoutMs: Int
  public init(quietMs: Int = 300, timeoutMs: Int = 3000) { self.quietMs = quietMs; self.timeoutMs = timeoutMs }
}

struct FrontApp {
  struct Prompt {
    /// The first words of the dialog, as a playbook would name it.
    var title: String
    /// Its whole text, cut.
    var text: String
    var kind: PermissionKind?
    var allowed = false
  }

  struct Looked {
    var tree: UITree
    /// The prompts that were answered, refused or allowed.
    var prompts: [Prompt] = []
    /// A prompt with no button that clearly refuses it: left as it is.
    var unanswered: String?
  }

  enum After {
    case app(Looked)
    /// Something else is in front; the words say what.
    case away(String, Looked)
    /// The app is in front, and its screen gives no name to anything: nobody who depends on names can go on from here.
    case blind(String, Looked)
  }

  let device: DeviceDriver
  let appId: String
  let pace: Pace
  let progress: (String) -> Void
  /// What the questionnaire allows.
  var allowed: Set<PermissionKind> = []
  /// Taps the button. True when the button grants.
  let tap: (UIElement, UITree, Bool) async throws -> Void

  private func settle() async { _ = try? await device.waitForSettle(quietMs: pace.quietMs, timeoutMs: pace.timeoutMs) }

  /// Refuses the permission prompts on screen (a few in a row). Returns what is behind them and what was refused.
  func decline(_ first: UITree) async throws -> Looked {
    var out = Looked(tree: first)
    for _ in 0..<3 {
      guard let prompt = DiscoveryPrompt(out.tree) else { break }
      let kind = PermissionPrompts.read(out.tree)?.kind
      var grant: UIElement?
      if let kind, allowed.contains(kind) {
        let android = out.tree.platform == .android
        let requester = android ? await device.permissionRequester() : nil, name = android ? nil : await device.appName(appId)
        grant = PermissionPrompts.grant(in: out.tree, appId: appId, requester: requester, appName: name)
      }
      guard let button = grant ?? prompt.refuse else {
        progress("permission prompt with no button that clearly refuses it, not touched: \(prompt.text.prefix(160))")
        out.unanswered = String(prompt.text.prefix(160))
        break
      }
      let what = kind.map { " (\($0.rawValue))" } ?? ""
      let by = grant != nil ? "allowed by .suite/discovery.yaml with" : "declined with"
      progress("permission prompt\(what), \(by) \"\(button.label ?? button.identifier ?? "")\": \(prompt.text.prefix(160))")
      try await tap(button, out.tree, grant != nil)
      await settle()
      out.tree = try await device.snapshot()
      out.prompts.append(Prompt(title: prompt.title, text: String(prompt.text.prefix(160)), kind: kind, allowed: grant != nil))
    }
    return out
  }

  static func blind(_ label: String) -> String {
    "the screen after \(label) names none of its controls or texts to the accessibility service, so it cannot be read; a screen reader finds nothing there either"
  }

  /// What is in front after a move called `label`, with prompts that came up declined.
  func look(after label: String, _ first: Looked) async throws -> After {
    var out = first
    // A sheet on its way in or out can read as an empty screen for a moment: look again before giving up.
    var again = 0
    while Self.leftApp(out.tree), pace.timeoutMs > 0, again < 3 {
      try await Task.sleep(nanoseconds: 1_000_000_000)
      out.tree = try await device.snapshot()
      again += 1
    }
    if let absence = out.tree.absence {
      return .away(absence == .notRunning ? "the app stopped running after \(label)" : "the app is no longer in front after \(label)", out)
    }
    if Self.leftApp(out.tree) {
      let nameless = out.tree.elements.allSatisfy { ($0.label ?? $0.identifier) == nil }
      if nameless, out.tree.platform == .ios { return .blind(Self.blind(label), out) }
      if nameless, await device.foregroundApp() == appId { return .blind(Self.blind(label), out) }
      let seen = out.tree.elements.compactMap { $0.label ?? $0.identifier }.prefix(4).joined(separator: " / ")
      return .away("the app is no longer in front after \(label) (on screen: \(seen.isEmpty ? "nothing" : seen))", out)
    }
    var front = await device.foregroundApp()
    if let f = front, DiscoveryPrompt.controllers.contains(f) {
      // The prompt can be a moment behind the screen that was read.
      try await Task.sleep(nanoseconds: pace.timeoutMs > 0 ? 1_000_000_000 : 0)
      let behind = try await decline(try await device.snapshot())
      out.tree = behind.tree; out.prompts += behind.prompts; out.unanswered = behind.unanswered
      front = await device.foregroundApp()
    }
    if let front, front != appId { return .away("\(front) came to the front after \(label)", out) }
    return .app(out)
  }

  /// The device shows no app or the home screen: iOS shows status-bar items only outside the app's own tree.
  static func leftApp(_ t: UITree) -> Bool {
    if t.absence != nil { return true }
    let named = t.elements.filter { ($0.label ?? $0.identifier) != nil }
    if named.isEmpty { return true }
    guard t.platform == .ios else { return false }
    return t.elements.contains { $0.frame.height > 0 && $0.frame.y >= 0 && $0.frame.y + $0.frame.height < t.screenSize.y * 0.05 && $0.frame.height < 30 }
  }
}
