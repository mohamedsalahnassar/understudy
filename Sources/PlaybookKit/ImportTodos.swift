// Unfinished import drafts. The importers leave a `TODO(import)` comment for everything they could not convert, and tag the
// scenario. The runner ignores comments, so such a playbook can pass while it checks less than the test it came from.
import Foundation
import UnderstudyCore

public enum ImportTodos {
  public static let tag = "import-todo"
  static let marker = "TODO(import)"
  /// Where the parser keeps the number of notes (in `PlaybookMeta.extra`): comments don't survive parsing.
  static let key = "importTodos"

  static func count(in text: String) -> Int { text.components(separatedBy: marker).count - 1 }

  /// Why this playbook is a draft; nil when nothing marks it as one.
  public static func problem(in p: Playbook) -> String? {
    func tagged(_ tags: [String]) -> Bool { tags.contains { $0 == tag || $0 == "@" + tag } }
    let notes = p.meta.extra[key].flatMap(Int.init) ?? 0
    let scenarios = p.scenarios.filter { tagged($0.tags) }.count
    var why: [String] = []
    if notes > 0 { why.append("\(notes) open \(marker) note\(notes == 1 ? "" : "s")") }
    if tagged(p.meta.tags) { why.append("the playbook is tagged @\(tag)") }
    if scenarios > 0 { why.append("\(scenarios) of \(p.scenarios.count) scenarios tagged @\(tag)") }
    guard !why.isEmpty else { return nil }
    return "UNFINISHED IMPORT DRAFT (\(why.joined(separator: ", "))): it may pass while checking less than the test it came from"
  }
}
