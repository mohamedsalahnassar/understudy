// What a permission prompt asks for, and the one button that may grant it when `.suite/discovery.yaml` lists that kind.
// Everything here errs towards declining: an unknown kind, two kinds, another wording or language, another app.
import Foundation
import UnderstudyCore

public enum PermissionKind: String, CaseIterable, Codable, Sendable {
  case notifications, camera, microphone, photos, contacts, calendar, reminders, location, bluetooth
  case localNetwork = "local-network"
  case motion, files

  /// Asked for by name often enough to be told why not. None of these is ever granted.
  static let never = ["tracking", "health", "passwords", "device-admin", "overlay", "accessibility", "install-unknown-apps",
                      "exact-alarms", "all-files-access", "full-file-access"]

  /// What is wrong with a list from the questionnaire, or nil.
  public static func problem(_ names: [String]) -> String? {
    guard let bad = names.first(where: { PermissionKind(rawValue: $0) == nil }) else { return nil }
    let why = never.contains(bad.lowercased()) ? "\"\(bad)\" is never allowed by discovery" : "unknown permission \"\(bad)\""
    return "allowedPermissions: \(why). The valid names are \(allCases.map(\.rawValue).joined(separator: ", "))"
  }
}

enum PermissionNotes {
  /// A test's `interruptions:` entries: what was allowed is accepted on replay, what was declined is declined again.
  static func entries(_ all: [(title: String, allowed: Bool)], keep: (String) -> Bool = { _ in true }) -> String {
    var lines: [String: String] = [:]
    for (title, allowed) in all {
      let t = String(title.replacingOccurrences(of: "\"", with: "'").split(whereSeparator: \.isNewline).joined(separator: " ").prefix(80))
      if !t.isEmpty, keep(t) { lines[t] = allowed ? "accept" : "dismiss" }
    }
    guard !lines.isEmpty else { return "" }
    return "interruptions:\n" + lines.keys.sorted().map { "  \(PlaybookText.quoted($0)): \(lines[$0]!)" }.joined(separator: "\n") + "\n"
  }
}

enum PermissionPrompts {
  // Whole sentences as the systems write them, in English, lowercased and with plain quotes.
  private static let android: [PermissionKind: [String]] = [
    .notifications: ["send you notifications"], .camera: ["take pictures and record video"], .microphone: ["record audio"],
    .location: ["access this device's location"], .contacts: ["access your contacts", "access contacts and accounts on this device"], .calendar: ["access your calendar"],
    .photos: ["access photos and videos on this device", "access photos and media on this device"],
    .bluetooth: ["find, connect to, and determine the relative position of nearby devices"], .motion: ["access your physical activity"],
  ]
  private static let apple: [PermissionKind: [String]] = [
    // iOS 27 also asks as a question: `Allow "N" to access your calendar?`.
    .notifications: ["N would like to send you notifications", "allow N to send you notifications?"], .camera: ["N would like to access the camera", "allow N to access the camera?"],
    .microphone: ["N would like to access the microphone", "allow N to access the microphone?"],
    .photos: ["N would like to access your photo library", "N would like to add to your photos", "allow N to access your photo library?", "allow N to add to your photos?"],
    .contacts: ["N would like to access your contacts", "allow N to access your contacts?"],
    .calendar: ["N would like to access your calendar", "N would like full access to your calendar", "N would like to add to your calendar",
                "allow N to access your calendar?", "allow N full access to your calendar?", "allow N to add to your calendar?"],
    .reminders: ["N would like to access your reminders", "N would like full access to your reminders", "allow N to access your reminders?", "allow N full access to your reminders?"],
    .location: ["allow N to use your location?"], .bluetooth: ["N would like to use bluetooth"],
    .localNetwork: ["N would like to find and connect to devices on your local network", "allow N to find devices on local networks?"],
    .motion: ["N would like to access your motion & fitness activity", "allow N to access your motion & fitness activity?"],
  ]
  /// The services a simulator's prompt names in its identifiers.
  private static let services: [String: PermissionKind] = [
    "addressbook": .contacts, "photos": .photos, "photosadd": .photos, "camera": .camera, "microphone": .microphone,
    "calendar": .calendar, "reminders": .reminders, "motion": .motion, "bluetoothalways": .bluetooth,
  ]

  struct Read: Equatable {
    var kind: PermissionKind
    /// The app's name as an iOS prompt quotes it; empty on Android.
    var appName: String
  }

  /// The one kind the prompt asks for, or nil.
  static func read(_ tree: UITree) -> Read? {
    if tree.platform == .android {
      let messages = tree.elements.filter { $0.identifier == "permission_message" }.compactMap(\.label)
      guard messages.count == 1 else { return nil }
      let said = Popup.plain(messages[0])
      for (kind, phrases) in android {
        for p in phrases where said.range(of: "^allow ((?! to ).)+ to \(NSRegularExpression.escapedPattern(for: p))\\?$", options: .regularExpression) != nil {
          return Read(kind: kind, appName: "")
        }
      }
      return nil
    }
    guard let popup = Popup(tree), popup.isSystem else { return nil }
    let title = Popup.plain(popup.title)
    var found: Read?
    for (kind, shapes) in apple {
      for shape in shapes {
        let parts = shape.components(separatedBy: "N ")
        guard parts.count == 2 else { continue }
        let start = parts[0] + "\"", end = "\" " + parts[1]
        guard title.hasPrefix(start), title.hasSuffix(end), title.count > start.count + end.count else { continue }
        let name = String(title.dropFirst(start.count).dropLast(end.count))
        if !name.contains("\"") { found = Read(kind: kind, appName: name) }
      }
    }
    // A prompt that names its service has to agree with its words.
    let named = tree.elements.compactMap(\.identifier).filter { $0.lowercased().hasPrefix("ktccservice") }
      .map { $0.dropFirst("ktccservice".count).prefix { $0 != "-" }.lowercased() }
    guard let found, named.allSatisfy({ services[$0] == found.kind }) else { return nil }
    return found
  }

  /// The narrowest button that grants. `requester`: the app Android says asked; `appName`: what iOS calls the app under
  /// test. Nil when anything is not certain.
  static func grant(in tree: UITree, appId: String, requester: String?, appName: String?) -> UIElement? {
    guard let read = read(tree) else { return nil }
    let buttons = tree.elements.filter { $0.role == "button" && $0.enabled }
    if tree.platform == .android {
      guard requester == appId, tree.elements.contains(where: { $0.identifier?.hasPrefix("permission_deny") == true }) else { return nil }
      var wanted = ["permission_allow_foreground_only_button", "permission_allow_one_time_button", "permission_allow_button"]
      if read.kind == .photos { wanted.append("permission_allow_all_button") }
      return wanted.lazy.compactMap { id in buttons.first { $0.identifier == id } }.first
    }
    guard let appName, read.appName == Popup.plain(appName), let popup = Popup(tree) else { return nil }
    let said = popup.buttons.map { Popup.plain($0.label ?? "") }
    let known: Set<String> = ["don't allow", "allow", "ok", "allow while using app", "allow once", "allow full access", "limit access…", "limit access..."]
    guard said.contains("don't allow"), said.allSatisfy(known.contains) else { return nil }
    return ["allow while using app", "allow once", "allow", "ok", "allow full access"].lazy
      .compactMap { w in popup.buttons.first { $0.enabled && Popup.plain($0.label ?? "") == w } }.first
  }
}
