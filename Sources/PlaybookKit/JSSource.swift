// Just enough JavaScript/TypeScript lexing to find step definitions, their bodies and their selectors.
// No AST: comments, strings, template and regex literals are recognised so brackets can be matched.
import Foundation

struct JSSource {
  let chars: [Character]
  /// Same length as `chars`: comments and the insides of literals are replaced by spaces, so
  /// structural regular expressions cannot match inside them.
  let code: [Character]
  private(set) var literals: [(range: Range<Int>, value: String)] = []
  private(set) var comments: [Range<Int>] = []

  init(_ text: String) {
    chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
    var code = chars
    var i = 0
    var lastSignificant: Character = "("
    var lastWord = ""
    let n = chars.count

    func blank(_ r: Range<Int>) {
      for k in r where code[k] != "\n" { code[k] = " " }
    }

    while i < n {
      let c = chars[i]
      let next: Character = i + 1 < n ? chars[i + 1] : " "
      if c == "/" && next == "/" {
        var j = i
        while j < n && chars[j] != "\n" { j += 1 }
        comments.append(i..<j)
        blank(i..<j)
        i = j
      } else if c == "/" && next == "*" {
        var j = i + 2
        while j + 1 < n && !(chars[j] == "*" && chars[j + 1] == "/") { j += 1 }
        j = min(n, j + 2)
        comments.append(i..<j)
        blank(i..<j)
        i = j
      } else if c == "\"" || c == "'" || c == "`" {
        var j = i + 1
        var value = ""
        while j < n && chars[j] != c {
          if chars[j] == "\\" && j + 1 < n {
            value.append(chars[j + 1] == "n" ? "\n" : chars[j + 1])
            j += 2
            continue
          }
          if c != "`" && chars[j] == "\n" { break }
          value.append(chars[j])
          j += 1
        }
        let end = min(n, j + 1)
        literals.append((i..<end, value))
        blank((i + 1)..<max(i + 1, end - 1))
        i = end
        lastSignificant = ")"
        lastWord = ""
      } else if c == "/" && (Self.regexMayFollow(lastSignificant) || lastWord == "return") {
        var j = i + 1
        var inClass = false
        while j < n && chars[j] != "\n" {
          if chars[j] == "\\" { j += 2; continue }
          if chars[j] == "[" { inClass = true }
          if chars[j] == "]" { inClass = false }
          if chars[j] == "/" && !inClass { break }
          j += 1
        }
        let end = min(n, j + 1)
        blank((i + 1)..<max(i + 1, end - 1))
        i = end
        lastSignificant = ")"
        lastWord = ""
      } else {
        if c.isLetter || c.isNumber || c == "_" || c == "$" {
          if i > 0 && (chars[i - 1].isLetter || chars[i - 1].isNumber || chars[i - 1] == "_") { lastWord.append(c) }
          else { lastWord = String(c) }
          lastSignificant = c
        } else if !c.isWhitespace {
          lastSignificant = c
          lastWord = ""
        }
        i += 1
      }
    }
    self.code = code
  }

  private static func regexMayFollow(_ c: Character) -> Bool { "(,=:[!&|?{};+-*%<>~^".contains(c) }

  var codeString: String { String(code) }

  func text(_ r: Range<Int>) -> String { String(chars[r]) }

  func line(of index: Int) -> Int { chars[0..<min(index, chars.count)].reduce(1) { $0 + ($1 == "\n" ? 1 : 0) } }

  /// Index just past the bracket matching the one at `open`.
  func match(_ open: Int) -> Int? {
    var depth = 0
    for i in open..<code.count {
      switch code[i] {
      case "(", "[", "{": depth += 1
      case ")", "]", "}":
        depth -= 1
        if depth == 0 { return i + 1 }
      default: break
      }
    }
    return nil
  }

  /// Matches of a regular expression against `code`, as Character index ranges.
  func find(_ pattern: String, in range: Range<Int>? = nil) -> [[Range<Int>?]] {
    let r = range ?? 0..<code.count
    let s = String(code[r])
    guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
    let ns = s as NSString
    return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
      (0..<m.numberOfRanges).map { g in
        guard m.range(at: g).location != NSNotFound, let sr = Range(m.range(at: g), in: s) else { return nil }
        let lo = r.lowerBound + s.distance(from: s.startIndex, to: sr.lowerBound)
        return lo..<(lo + s.distance(from: sr.lowerBound, to: sr.upperBound))
      }
    }
  }

  func literals(in r: Range<Int>) -> [String] {
    literals.filter { r.contains($0.range.lowerBound) }.map(\.value)
  }
}

/// Removes the common indentation of a block of code and its leading/trailing blank lines.
func dedent(_ block: String) -> String {
  var lines = block.components(separatedBy: "\n")
  while let f = lines.first, f.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
  while let f = lines.last, f.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
  let common = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    .map { $0.prefix(while: { $0 == " " || $0 == "\t" }).count }.min() ?? 0
  return lines.map { String($0.dropFirst(min(common, $0.count))) }.joined(separator: "\n")
}
