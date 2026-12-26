// The `interruptions` front-matter key: what to do with a pop-up no step asked for.
//
//   interruptions: fail                         # one answer for all of them: dismiss | accept | fail
//   interruptions:                              # or by text, with an answer for the rest
//     "access your camera": accept
//     default: fail
import Foundation
import UnderstudyCore

public struct InterruptionPolicy: Equatable, Sendable {
  public enum Action: String, CaseIterable, Sendable { case dismiss, accept, fail }
  public static let key = "interruptions"

  /// Part of the pop-up's text -> what to do. The longest text that matches wins.
  public var named: [String: Action] = [:]
  /// What the playbook says about every other pop-up. Nil when it says nothing: known harmless ones are dismissed, the rest fails.
  public var fallback: Action?

  public init(named: [String: Action] = [:], fallback: Action? = nil) { self.named = named; self.fallback = fallback }

  /// `raw` is the value as kept in `PlaybookMeta.extra`: a word, or the map as JSON.
  public init(_ raw: String?) throws {
    guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return }
    func action(_ v: Any, _ name: String) throws -> Action {
      guard let a = (v as? String).flatMap(Action.init(rawValue:)) else {
        throw UnderstudyError("playbook", "front-matter `\(Self.key)`\(name) must be one of \(Action.allCases.map(\.rawValue).joined(separator: ", "))")
      }
      return a
    }
    guard raw.hasPrefix("{"), let map = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
      fallback = try action(raw, ""); return
    }
    for (text, v) in map {
      let a = try action(v, ".\"\(text)\"")
      if text == "default" { fallback = a; continue }
      guard text.contains(where: \.isLetter) else { throw UnderstudyError("playbook", "front-matter `\(Self.key)` has an entry without a text") }
      named[text] = a
    }
  }
}
