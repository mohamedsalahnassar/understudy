// `requires` / `provides` / `invalidates` predicates, and the step annotations for typed checks and captures.
import Foundation
import UnderstudyCore

/// Foundation has a `Predicate` too; inside this module the name means the playbook one.
typealias Predicate = UnderstudyCore.Predicate

public enum PredicateParser {
  static let ops = ["==", "!=", ">=", "<=", ">", "<"]

  /// `user.logged_in(role=retail)`, `cart.items == 1`, `cart.item.sku == "X"`, `screen == Settings`, `cart.has_items`.
  public static func parse(_ raw: String) throws -> UnderstudyCore.Predicate {
    let text = raw.trimmingCharacters(in: .whitespaces)
    func bad(_ why: String) -> UnderstudyError { UnderstudyError("predicate", "`\(raw)`: \(why)") }
    var rest = Substring(text)
    // Name: letters, digits, `_`, `.` and `-` (bare names look like `logged-in`).
    let nameEnd = rest.firstIndex { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-") } ?? rest.endIndex
    let name = String(rest[..<nameEnd])
    guard let first = name.first, first.isLetter || first == "_", !name.hasSuffix("."), !name.hasSuffix("-") else {
      throw bad("a predicate starts with a name like `cart.items`")
    }
    rest = rest[nameEnd...].drop { $0 == " " }
    var args: [String: String] = [:]
    if rest.first == "(" {
      guard let close = closing(rest) else { throw bad("`(` is not closed") }
      let inner = rest[rest.index(after: rest.startIndex)..<close]
      for part in split(inner) where !part.trimmingCharacters(in: .whitespaces).isEmpty {
        let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard kv.count == 2, !kv[0].isEmpty else { throw bad("arguments look like `(role=retail)`") }
        args[kv[0]] = unquote(kv[1])
      }
      rest = rest[rest.index(after: close)...].drop { $0 == " " }
    }
    guard !rest.isEmpty else { return Predicate(raw: text, name: name, args: args) }
    guard let op = ops.first(where: { rest.hasPrefix($0) }) else { throw bad("expected an operator (\(ops.joined(separator: " ")))") }
    let value = unquote(rest.dropFirst(op.count).trimmingCharacters(in: .whitespaces))
    guard !value.isEmpty else { throw bad("`\(op)` needs a value") }
    return Predicate(raw: text, name: name, args: args, op: op, value: value)
  }

  /// The same predicate with `{{…}}` and `<…>` placeholders filled.
  public static func parse(_ raw: String, filling fill: (String) -> String) throws -> UnderstudyCore.Predicate { try parse(fill(raw)) }

  static func unquote(_ s: String) -> String {
    let t = s.trimmingCharacters(in: .whitespaces)
    if t.count >= 2, let f = t.first, f == t.last, f == "\"" || f == "'" { return String(t.dropFirst().dropLast()) }
    return t
  }
  private static func closing(_ s: Substring) -> String.Index? {
    var quote: Character?
    for i in s.indices.dropFirst() {
      let c = s[i]
      if let q = quote { if c == q { quote = nil } } else if c == "\"" || c == "'" { quote = c } else if c == ")" { return i }
    }
    return nil
  }
  private static func split(_ s: Substring) -> [String] {
    var out: [String] = [], cur = "", quote: Character?
    for c in s {
      if let q = quote { cur.append(c); if c == q { quote = nil }; continue }
      if c == "\"" || c == "'" { quote = c; cur.append(c) } else if c == "," { out.append(cur); cur = "" } else { cur.append(c) }
    }
    out.append(cur)
    return out
  }
}

/// What a step says beyond its words: a typed check `[id]` at the end, or `, captured as name`.
public enum StepAnnotations {
  private static let checkPattern = try! NSRegularExpression(pattern: #"\s*\[([A-Za-z0-9][A-Za-z0-9._-]*)\]\s*$"#)
  private static let capturePattern = try! NSRegularExpression(pattern: #",?\s+captured as\s+`?([A-Za-z_][A-Za-z0-9_]*)`?\s*\.?\s*$"#, options: .caseInsensitive)
  private static let examplePattern = try! NSRegularExpression(pattern: #"`([^`]+)`"#)

  /// "And the backend confirms the order [order-in-backend]" -> ("And the backend confirms the order", "order-in-backend").
  public static func check(in text: String) -> (body: String, id: String)? {
    let ns = text as NSString
    guard let m = checkPattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
    return (ns.substring(to: m.range.location), ns.substring(with: m.range(at: 1)))
  }

  /// "… like `A-12345678`, captured as order_id" -> (text before, "order_id", example "A-12345678").
  public static func capture(in text: String) -> (body: String, name: String, example: String?)? {
    let ns = text as NSString
    guard let m = capturePattern.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
    let body = ns.substring(to: m.range.location)
    let b = body as NSString
    let example = examplePattern.matches(in: body, range: NSRange(location: 0, length: b.length)).last.map { b.substring(with: $0.range(at: 1)) }
    return (body, ns.substring(with: m.range(at: 1)), example)
  }

  /// A pattern that matches texts shaped like the example: letters for letters, digits for digits, the rest as written.
  /// `A-12345678` -> `[A-Z]-[0-9]{8}`.
  public static func pattern(like example: String) -> String {
    var out = "", last: String?, count = 0
    func flush() {
      guard let l = last else { return }
      out += count > 1 ? "\(l){\(count)}" : l
      last = nil; count = 0
    }
    for c in example {
      let cls: String
      if c.isASCII && c.isNumber { cls = "[0-9]" } else if c.isASCII && c.isUppercase { cls = "[A-Z]" }
      else if c.isASCII && c.isLowercase { cls = "[a-z]" } else { cls = NSRegularExpression.escapedPattern(for: String(c)) }
      if cls == last { count += 1 } else { flush(); last = cls; count = 1 }
    }
    flush()
    return out
  }
}

/// The JSONPath subset typed checks and recipes use: `$`, `$.a.b`, `$.lines[0].sku`, `$["odd key"]`.
public enum JSONPathLite {
  public enum Part: Equatable, Sendable { case key(String), index(Int) }

  public static func parse(_ path: String) -> [Part]? {
    var s = Substring(path.trimmingCharacters(in: .whitespaces))
    guard s.first == "$" else { return nil }
    s = s.dropFirst()
    var parts: [Part] = []
    while !s.isEmpty {
      if s.first == "." {
        s = s.dropFirst()
        let end = s.firstIndex { $0 == "." || $0 == "[" } ?? s.endIndex
        let key = String(s[..<end])
        guard !key.isEmpty else { return nil }
        parts.append(.key(key)); s = s[end...]
      } else if s.first == "[" {
        guard let close = s.firstIndex(of: "]") else { return nil }
        let inner = s[s.index(after: s.startIndex)..<close].trimmingCharacters(in: .whitespaces)
        if let i = Int(inner), i >= 0 { parts.append(.index(i)) }
        else if inner.count >= 2, let q = inner.first, q == inner.last, q == "\"" || q == "'" { parts.append(.key(String(inner.dropFirst().dropLast()))) }
        else { return nil }
        s = s[s.index(after: close)...]
      } else { return nil }
    }
    return parts
  }

  /// The value at `path` in a decoded JSON value, or nil when the path leads nowhere.
  public static func value(at path: String, in json: Any) -> Any? {
    guard let parts = parse(path) else { return nil }
    var cur: Any = json
    for p in parts {
      switch p {
      case let .key(k): guard let d = cur as? [String: Any], let v = d[k] else { return nil }; cur = v
      case let .index(i): guard let a = cur as? [Any], i < a.count else { return nil }; cur = a[i]
      }
    }
    return cur
  }
}
