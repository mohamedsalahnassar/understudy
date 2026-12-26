// Finds cucumber-js / WebdriverIO step definitions and follows their page-object calls to selectors.
import Foundation
import UnderstudyCore

struct StepDefinition {
  var file: URL
  var line: Int
  var pattern: String          // as written, e.g. `/^I am on (a|b)$/` or `'I see {string}'`
  var regex: NSRegularExpression
  var body: String
  var calls: [String]
  var literals: [String]
  var imports: [String: URL]

  /// Captured arguments when the definition matches the step text.
  func match(_ text: String) -> [String]? {
    let ns = text as NSString
    guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
    return (1..<max(1, m.numberOfRanges)).compactMap {
      m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0))
    }
  }
}

enum StepDefinitionScanner {
  static let extensions: Set<String> = ["ts", "js", "mjs", "cjs", "tsx", "jsx"]

  static func scan(directory: URL) throws -> (definitions: [StepDefinition], warnings: [String]) {
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) else {
      throw UnderstudyError("import", "step definition path not found: \(directory.path)")
    }
    var files: [URL] = []
    if isDirectory.boolValue {
      let walker = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil)
      while let url = walker?.nextObject() as? URL {
        if url.lastPathComponent == "node_modules" { walker?.skipDescendants(); continue }
        if extensions.contains(url.pathExtension.lowercased()) { files.append(url) }
      }
    } else {
      files = [directory]
    }
    var definitions: [StepDefinition] = []
    var warnings: [String] = []
    for file in files.sorted(by: { $0.path < $1.path }) {
      guard let text = try? String(contentsOf: file, encoding: .utf8) else {
        warnings.append("cannot read \(file.lastPathComponent)")
        continue
      }
      let found = scan(text: text, file: file)
      definitions += found.definitions
      warnings += found.warnings
    }
    return (definitions, warnings)
  }

  static func scan(text: String, file: URL) -> (definitions: [StepDefinition], warnings: [String]) {
    let src = JSSource(text)
    let imports = self.imports(src, file: file)
    var out: [StepDefinition] = []
    var warnings: [String] = []
    for m in src.find("(?<![\\w$.])(Given|When|Then|And|But|defineStep)\\s*(\\()") {
      guard let paren = m[2], let end = src.match(paren.lowerBound) else { continue }
      var i = paren.upperBound
      while i < end && (src.chars[i].isWhitespace || src.comments.contains { $0.contains(i) }) { i += 1 }
      guard i < end else { continue }
      let line = src.line(of: paren.lowerBound)
      let parsed: (pattern: String, regex: String, flags: String, after: Int)?
      if src.chars[i] == "/" {
        var j = i + 1
        var inClass = false
        while j < end && src.chars[j] != "\n" {
          if src.chars[j] == "\\" { j += 2; continue }
          if src.chars[j] == "[" { inClass = true }
          if src.chars[j] == "]" { inClass = false }
          if src.chars[j] == "/" && !inClass { break }
          j += 1
        }
        guard j < end, src.chars[j] == "/" else { continue }
        var k = j + 1
        while k < end && src.chars[k].isLetter { k += 1 }
        parsed = (src.text(i..<k), src.text((i + 1)..<j), src.text((j + 1)..<k), k)
      } else if let lit = src.literals.first(where: { $0.range.lowerBound == i }) {
        parsed = (src.text(lit.range), cucumberExpression(lit.value), "", lit.range.upperBound)
      } else {
        warnings.append("\(file.lastPathComponent):\(line): step pattern is not a literal; skipped")
        continue
      }
      guard let p = parsed else { continue }
      guard let regex = try? NSRegularExpression(pattern: p.regex, options: p.flags.contains("i") ? [.caseInsensitive] : []) else {
        warnings.append("\(file.lastPathComponent):\(line): cannot compile step pattern \(p.pattern); skipped")
        continue
      }
      let bodyRange = body(src, from: p.after, to: end - 1)
      out.append(StepDefinition(file: file, line: line, pattern: p.pattern, regex: regex,
                                body: dedent(src.text(bodyRange)), calls: calls(src, in: bodyRange),
                                literals: unique(src.literals(in: bodyRange)), imports: imports))
    }
    return (out, warnings)
  }

  /// The inside of the callback's braces (or the expression of a concise arrow function).
  private static func body(_ src: JSSource, from: Int, to: Int) -> Range<Int> {
    let range = from..<max(from, to)
    if let arrow = src.find("=>\\s*", in: range).first?[0] {
      var i = arrow.upperBound
      while i < range.upperBound && src.code[i].isWhitespace { i += 1 }
      if i < range.upperBound && src.code[i] == "{", let e = src.match(i) { return (i + 1)..<(e - 1) }
      return i..<range.upperBound
    }
    if let fn = src.find("function[^(]*", in: range).first?[0], fn.upperBound < range.upperBound,
       let params = src.match(fn.upperBound),
       let brace = (params..<range.upperBound).first(where: { src.code[$0] == "{" }), let e = src.match(brace) {
      return (brace + 1)..<(e - 1)
    }
    return range
  }

  static func calls(_ src: JSSource, in r: Range<Int>) -> [String] {
    unique(src.find("(?<![\\w$.])([A-Za-z_$][\\w$]*)\\s*\\.\\s*([A-Za-z_$][\\w$]*)\\s*\\(", in: r).compactMap { m in
      guard let o = m[1], let f = m[2] else { return nil }
      return "\(src.text(o)).\(src.text(f))"
    })
  }

  static func unique(_ list: [String]) -> [String] {
    var seen = Set<String>()
    return list.filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  // MARK: cucumber expressions

  static func cucumberExpression(_ e: String) -> String {
    var out = "^"
    var i = e.startIndex
    var word = ""          // literal run since the last space, for `a/b` alternation
    var alternatives: [String] = []
    func flush() {
      if alternatives.isEmpty { out += word } else { out += "(?:" + (alternatives + [word]).joined(separator: "|") + ")" }
      word = ""
      alternatives = []
    }
    while i < e.endIndex {
      let c = e[i]
      if c == "\\", e.index(after: i) < e.endIndex {
        i = e.index(after: i)
        word += NSRegularExpression.escapedPattern(for: String(e[i]))
      } else if c == "{", let close = e[i...].firstIndex(of: "}") {
        flush()
        switch String(e[e.index(after: i)..<close]) {
        case "int", "long", "short", "byte", "biginteger": out += "(-?\\d+)"
        case "float", "double", "bigdecimal": out += "(-?\\d*\\.?\\d+)"
        case "word": out += "([^\\s]+)"
        case "string": out += "(\"(?:[^\"\\\\]|\\\\.)*\"|'(?:[^'\\\\]|\\\\.)*')"
        default: out += "(.*)"
        }
        i = close
      } else if c == "(", let close = e[i...].firstIndex(of: ")") {
        word += "(?:" + NSRegularExpression.escapedPattern(for: String(e[e.index(after: i)..<close])) + ")?"
        i = close
      } else if c == "/" {
        alternatives.append(word)
        word = ""
      } else if c == " " {
        flush()
        out += " "
      } else {
        word += NSRegularExpression.escapedPattern(for: String(c))
      }
      i = e.index(after: i)
    }
    flush()
    return out + "$"
  }

  // MARK: page objects

  /// `import X from '…'`, `import {A, B} from '…'`, `const X = require('…')` for relative paths.
  static func imports(_ src: JSSource, file: URL) -> [String: URL] {
    var out: [String: URL] = [:]
    let patterns = ["(?<![\\w$.])import\\s+([^;'\"]+?)\\s+from\\s*(['\"])",
                    "(?<![\\w$.])(?:const|let|var)\\s+([^=;]+?)\\s*=\\s*require\\s*\\(\\s*(['\"])"]
    for pattern in patterns {
      for m in src.find(pattern) {
        guard let names = m[1], let quote = m[2],
              let lit = src.literals.first(where: { $0.range.lowerBound == quote.lowerBound }),
              lit.value.hasPrefix("."),
              let target = resolve(lit.value, from: file.deletingLastPathComponent()) else { continue }
        for name in src.text(names).components(separatedBy: CharacterSet(charactersIn: "{},")) {
          let parts = name.split(separator: " ")
          if let local = parts.last { out[String(local)] = target }
        }
      }
    }
    return out
  }

  private static func resolve(_ path: String, from dir: URL) -> URL? {
    let base = dir.appendingPathComponent(path).standardizedFileURL
    let stem = ["js", "mjs", "cjs", "jsx"].contains(base.pathExtension) ? base.deletingPathExtension() : base
    var candidates = [base]
    for ext in ["ts", "tsx", "js", "mjs"] {
      candidates.append(stem.appendingPathExtension(ext))
      candidates.append(base.appendingPathComponent("index.\(ext)"))
    }
    return candidates.first {
      var isDirectory: ObjCBool = false
      return FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }
  }
}

/// The selectors a page/screen object method touches.
struct PageObject {
  private let src: JSSource
  private var constants: [String: String] = [:]   // key in an object literal -> string value
  private var getters: [String: [String]] = [:]

  init(text: String) {
    src = JSSource(text)
    for lit in src.literals {
      // `KEY: 'value'`
      var i = lit.range.lowerBound - 1
      while i >= 0 && src.code[i].isWhitespace { i -= 1 }
      guard i > 0, src.code[i] == ":" else { continue }
      var j = i - 1
      while j >= 0 && (src.code[j].isLetter || src.code[j].isNumber || src.code[j] == "_") { j -= 1 }
      if j + 1 < i { constants[src.text((j + 1)..<i)] = lit.value }
    }
    for m in src.find("(?<![\\w$.])get\\s+([A-Za-z_$][\\w$]*)\\s*\\(\\s*\\)\\s*(\\{)") {
      guard let name = m[1], let brace = m[2], let end = src.match(brace.lowerBound) else { continue }
      getters[src.text(name)] = selectors(in: brace.upperBound..<(end - 1), seen: [])
    }
  }

  /// Selectors used by `method`, or the screen's own selector for inherited `waitForIsShown`-style calls.
  func selectors(method: String, seen: Set<String> = []) -> [String] {
    let name = NSRegularExpression.escapedPattern(for: method)
    for m in src.find("(?<![\\w$.])(?:(?:public|private|protected|static|async)\\s+)*\(name)\\s*(\\()") {
      guard let paren = m[1], let close = src.match(paren.lowerBound) else { continue }
      // A declaration is followed by `{` (possibly after a return type); a call is not.
      var i = close
      var depth = 0
      while i < src.code.count {
        let c = src.code[i]
        if c == "<" { depth += 1 } else if c == ">" { depth -= 1 }
        if depth == 0 && (c == "{" || c == ";" || c == "." || c == ",") { break }
        i += 1
      }
      guard i < src.code.count, src.code[i] == "{", let end = src.match(i) else { continue }
      return selectors(in: (i + 1)..<(end - 1), seen: seen.union([method]))
    }
    if method.hasPrefix("waitFor"), let m = src.find("(?<![\\w$.])super\\s*(\\()").first, let paren = m[1],
       let end = src.match(paren.lowerBound) {
      return selectors(in: paren.upperBound..<(end - 1), seen: [])
    }
    return getters[method] ?? []
  }

  private func selectors(in r: Range<Int>, seen: Set<String>) -> [String] {
    var out = src.literals(in: r).filter { $0.hasPrefix("~") || $0.hasPrefix("-ios") || $0.hasPrefix("//") || $0.hasPrefix("*//") || $0.hasPrefix("#") }
    for m in src.find("(?<![\\w$.])[A-Z_]{3,}(?:\\.[A-Z_][A-Z0-9_]*)+", in: r) {
      guard let whole = m[0], let key = src.text(whole).split(separator: ".").last, let v = constants[String(key)] else { continue }
      out.append(v)
    }
    for m in src.find("this\\.([A-Za-z_$][\\w$]*)", in: r) {
      guard let name = m[1].map(src.text), !seen.contains(name) else { continue }
      if let g = getters[name] { out += g }
      else { out += selectors(method: name, seen: seen) }
    }
    return StepDefinitionScanner.unique(out)
  }
}
