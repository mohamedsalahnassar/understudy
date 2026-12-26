// BM25 over name, description and parameter names, boosted by `prefer` patterns.
import Foundation
import UnderstudyCore

enum ToolSearch {
  static func tokens(_ text: String) -> [String] {
    // split camelCase, then on anything that is not a letter or digit
    var spaced = ""
    var prev: Character = " "
    for ch in text {
      if ch.isUppercase, prev.isLowercase || prev.isNumber { spaced.append(" ") }
      spaced.append(ch); prev = ch
    }
    return spaced.lowercased().split { !($0.isLetter || $0.isNumber) }.map { t in
      var s = String(t)
      if s.count > 3, s.hasSuffix("s"), !s.hasSuffix("ss") { s.removeLast() }
      return s
    }
  }

  static func parameterNames(_ spec: ToolSpec) -> [String] {
    guard let t = spec.inputSchemaJSON, let o = JSON.parse(t) as? [String: Any], let props = o["properties"] as? [String: Any] else { return [] }
    return props.keys.sorted()
  }

  static func rank(_ query: String, tools: [ToolSpec], prefer: [String], limit: Int) -> [ToolSpec] {
    let q = tokens(query)
    func preferred(_ t: ToolSpec) -> Bool { prefer.contains { globMatch($0, t.name) } }
    if q.isEmpty {
      let sorted = tools.enumerated().sorted { a, b in
        let pa = preferred(a.element), pb = preferred(b.element)
        return pa != pb ? pa : a.offset < b.offset
      }.map(\.element)
      return Array(sorted.prefix(max(limit, 0)))
    }
    // field weights: name ×3, parameters ×1, description ×1 (by repetition)
    let docs: [[String]] = tools.map { t in
      let nameTokens = tokens(t.name)
      return nameTokens + nameTokens + nameTokens + tokens(t.description) + tokens(parameterNames(t).joined(separator: " "))
    }
    let n = Double(docs.count)
    let avg = max(docs.map { Double($0.count) }.reduce(0, +) / max(n, 1), 1)
    var df: [String: Int] = [:]
    for d in docs { for t in Set(d) { df[t, default: 0] += 1 } }
    let k1 = 1.2, b = 0.75
    var scored: [(Int, Double)] = []
    for (i, d) in docs.enumerated() {
      var tf: [String: Int] = [:]
      for t in d { tf[t, default: 0] += 1 }
      var score = 0.0
      for term in q {
        guard let f = tf[term] else { continue }
        let idf = log(1 + (n - Double(df[term] ?? 0) + 0.5) / (Double(df[term] ?? 0) + 0.5))
        let ff = Double(f)
        score += idf * (ff * (k1 + 1)) / (ff + k1 * (1 - b + b * Double(d.count) / avg))
      }
      guard score > 0 else { continue }
      if preferred(tools[i]) { score = score * 1.5 + 0.5 }
      scored.append((i, score))
    }
    scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0 < $1.0 }
    return scored.prefix(max(limit, 0)).map { tools[$0.0] }
  }
}
