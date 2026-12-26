// A small parser for the subset of TypeScript/JavaScript and Swift that UI tests are written in. Both languages share
// one syntax tree, so one interpreter (CodeInterpreter.swift) can follow page objects and robots in either.
// It never guesses: a statement it cannot parse becomes `.unparsed` with its text, and the importers report it.
import Foundation

enum CodeLanguage { case js, swift }

indirect enum Expr {
  case string([StringPart])
  case number(Double)
  case bool(Bool)
  case null
  case ident(String)
  case implicitMember(String)                 // Swift `.intro`
  case member(Expr, String)
  case call(Expr, [Argument])
  case index(Expr, [Argument])
  case array([Expr])
  case object([(key: String, value: Expr)])
  case closure(FunctionDecl)
  case unary(String, Expr)
  case binary(String, Expr, Expr)
  case ternary(Expr, Expr, Expr)
  case assign(String, Expr, Expr)
  case other(String)                          // regex literals and the like
}
enum StringPart { case text(String), expr(Expr) }
struct Argument { var label: String?; var value: Expr }

enum Condition { case test(Expr), bind(String, Expr) }

struct Statement {
  indirect enum Kind {
    case expr(Expr)
    case declare(names: [String], destructured: Bool, value: Expr?, type: String?)
    case ret(Expr?)
    case branch(conditions: [Condition], then: [Statement], otherwise: [Statement], isGuard: Bool)
    case loop(name: String, over: Expr, body: [Statement])
    case choose(Expr, [(patterns: [Expr], isDefault: Bool, body: [Statement])])
    case function(FunctionDecl)
    case type(TypeDecl)
    case block([Statement])
    case leave                                // break, continue
    case unparsed(String)
  }
  var kind: Kind
  var line: Int
  var text: String
}

struct Parameter { var label: String?; var name: String; var keys: [String]?; var fallback: Expr?; var type: String? }

final class FunctionDecl {
  var name: String, params: [Parameter], body: [Statement], isStatic = false, isGetter = false, usesShorthand = false, isDefault = false
  init(name: String, params: [Parameter], body: [Statement]) { self.name = name; self.params = params; self.body = body }
}
final class TypeDecl {
  var name: String, kind: String, inherits: [String] = []
  var functions: [FunctionDecl] = []
  var properties: [(name: String, value: Expr?, isStatic: Bool, type: String?)] = []
  var cases: [(name: String, raw: Expr?)] = []
  var types: [TypeDecl] = []
  var isDefault = false                       // `export default class …`
  init(name: String, kind: String) { self.name = name; self.kind = kind }
}

struct Token {
  enum Kind { case ident, number, string, regex, punct, end }
  var kind: Kind
  var text: String
  var start: Int, end: Int
  var newline = false                         // first token on its line
  var spaced = false                          // whitespace before it
  var parts: [StringPart] = []
}

struct ParseProblem: Error { var message: String }

struct CodeParser {
  let language: CodeLanguage
  let chars: [Character]
  private(set) var tokens: [Token] = []
  private var p = 0
  private var noTrailingClosure = 0
  private let lineStarts: [Int]

  init(_ text: String, _ language: CodeLanguage) {
    self.language = language
    chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n"))
    var starts = [0]
    for (i, c) in chars.enumerated() where c == "\n" { starts.append(i + 1) }
    lineStarts = starts
    lex()
  }

  static func parse(_ text: String, _ language: CodeLanguage) -> [Statement] {
    var parser = CodeParser(text, language)
    return parser.statements(until: nil)
  }

  // MARK: lexer

  private static let operators = ["...", "===", "!==", "**=", "??=", "&&=", "||=", "..<", "=>", "->", "==", "!=", "<=", ">=", "&&", "||", "??", "?.",
                                  "+=", "-=", "*=", "/=", "++", "--", "**"]

  private mutating func lex() {
    var i = 0, newline = true, spaced = false
    let n = chars.count
    func at(_ k: Int) -> Character { k < n ? chars[k] : "\0" }
    func starts(_ s: String, _ k: Int) -> Bool { k + s.count <= n && Array(s).enumerated().allSatisfy { chars[k + $0.offset] == $0.element } }
    while i < n {
      let c = chars[i]
      if c == "\n" { newline = true; spaced = true; i += 1; continue }
      if c.isWhitespace { spaced = true; i += 1; continue }
      if c == "/", at(i + 1) == "/" { while i < n, chars[i] != "\n" { i += 1 }; continue }
      if c == "/", at(i + 1) == "*" {
        var depth = 1
        i += 2
        while i < n, depth > 0 {
          if starts("*/", i) { depth -= 1; i += 2 } else if language == .swift, starts("/*", i) { depth += 1; i += 2 } else { i += 1 }
        }
        spaced = true
        continue
      }
      var t = Token(kind: .punct, text: String(c), start: i, end: i + 1, newline: newline, spaced: spaced)
      newline = false; spaced = false
      if c.isLetter || c == "_" || c == "$" || c == "`" && language == .swift || c == "#" && at(i + 1).isLetter {
        var j = i + 1
        while j < n, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" || chars[j] == "$" || chars[j] == "`" && language == .swift { j += 1 }
        t.kind = .ident; t.text = String(chars[i..<j]).replacingOccurrences(of: "`", with: ""); t.end = j
      } else if c == "@", language == .swift || at(i + 1).isLetter {     // attribute or decorator: not a token
        var j = i + 1
        while j < n, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" { j += 1 }
        if at(j) == "(" {
          var depth = 0
          while j < n { if chars[j] == "(" { depth += 1 } else if chars[j] == ")" { depth -= 1; if depth == 0 { j += 1; break } }; j += 1 }
        }
        newline = t.newline; spaced = true
        i = j
        continue
      } else if c.isNumber {
        var j = i + 1
        while j < n, chars[j].isLetter || chars[j].isNumber || chars[j] == "_" || chars[j] == "." && at(j + 1).isNumber { j += 1 }
        t.kind = .number; t.text = String(chars[i..<j]).replacingOccurrences(of: "_", with: ""); t.end = j
      } else if c == "\"" || language == .js && (c == "'" || c == "`") || c == "#" && (at(i + 1) == "\"" || at(i + 1) == "#") {
        (t.parts, t.end) = string(from: i)
        t.kind = .string
      } else if c == "/", language == .js, regexMayFollow() {
        var j = i + 1, inClass = false
        while j < n, chars[j] != "\n", inClass || chars[j] != "/" {
          if chars[j] == "\\" { j += 1 } else if chars[j] == "[" { inClass = true } else if chars[j] == "]" { inClass = false }
          j += 1
        }
        j = min(n, j + 1)
        while j < n, chars[j].isLetter { j += 1 }
        t.kind = .regex; t.text = String(chars[i..<j]); t.end = j
      } else if let op = Self.operators.first(where: { starts($0, i) }) {
        // `a? .b : c` aside, `?.` is optional chaining; in `x ?.5 : 1` it never matters here.
        t.text = op; t.end = i + op.count
      }
      tokens.append(t)
      i = t.end
    }
    tokens.append(Token(kind: .end, text: "", start: n, end: n, newline: true))
  }

  private func regexMayFollow() -> Bool {
    guard let last = tokens.last else { return true }
    switch last.kind {
    case .ident: return ["return", "typeof", "case", "in", "of"].contains(last.text)
    case .number, .string, .regex: return false
    default: return ![")", "]", "}"].contains(last.text)
    }
  }

  private func string(from start: Int) -> ([StringPart], Int) {
    let n = chars.count
    var i = start, hashes = 0
    while i < n, chars[i] == "#" { hashes += 1; i += 1 }
    let quote = chars[i]
    let triple = language == .swift && i + 2 < n && chars[i + 1] == "\"" && chars[i + 2] == "\""
    i += triple ? 3 : 1
    var parts: [StringPart] = [], text = ""
    func closes(_ k: Int) -> Int? {
      let quotes = triple ? 3 : 1
      guard k + quotes + hashes <= n, (0..<quotes).allSatisfy({ chars[k + $0] == quote }), (0..<hashes).allSatisfy({ chars[k + quotes + $0] == "#" }) else { return nil }
      return k + quotes + hashes
    }
    func interpolation(_ open: Int, _ close: Character) -> (Expr, Int) {
      let opener = chars[open]
      var depth = 0, j = open, inString: Character?
      while j < n {
        if let q = inString { if chars[j] == "\\" { j += 1 } else if chars[j] == q { inString = nil } }
        else if chars[j] == "\"" || language == .js && chars[j] == "'" { inString = chars[j] }
        else if chars[j] == opener { depth += 1 } else if chars[j] == close { depth -= 1; if depth == 0 { break } }
        j += 1
      }
      let inner = String(chars[min(open + 1, n)..<max(min(open + 1, n), min(j, n))])
      var sub = CodeParser(inner, language)
      return ((try? sub.expression()) ?? .other(inner), min(n, j + 1))
    }
    while i < n {
      if let end = closes(i) {
        if !text.isEmpty || parts.isEmpty { parts.append(.text(triple ? Self.block(text) : text)) }
        return (parts, end)
      }
      let c = chars[i]
      if c == "\n", !triple, quote != "`" { break }          // unterminated
      if c == "\\", hashes == 0 || i + 1 < n && chars[i + 1] == "#" {
        let e = i + 1 + hashes
        guard e < n else { break }
        if language == .swift, chars[e] == "(" {
          if !text.isEmpty { parts.append(.text(text)); text = "" }
          let (x, next) = interpolation(e, ")")
          parts.append(.expr(x)); i = next
          continue
        }
        switch chars[e] {
        case "n": text.append("\n")
        case "t": text.append("\t")
        case "u":
          var digits = "", j = e + 1
          if j < n, chars[j] == "{" { j += 1; while j < n, chars[j] != "}" { digits.append(chars[j]); j += 1 }; j += 1 }
          else { while j < n, digits.count < 4, chars[j].isHexDigit { digits.append(chars[j]); j += 1 } }
          if let v = UInt32(digits, radix: 16), let u = Unicode.Scalar(v) { text.unicodeScalars.append(u) }
          i = j
          continue
        default: text.append(chars[e])
        }
        i = e + 1
        continue
      }
      if language == .js, quote == "`", c == "$", i + 1 < n, chars[i + 1] == "{" {
        if !text.isEmpty { parts.append(.text(text)); text = "" }
        let (x, next) = interpolation(i + 1, "}")
        parts.append(.expr(x)); i = next
        continue
      }
      text.append(c)
      i += 1
    }
    parts.append(.text(text))
    return (parts, max(i, start + 1))
  }
  private static func block(_ s: String) -> String { dedent(s) }

  // MARK: token helpers

  private var t: Token { tokens[p] }
  private func peek(_ k: Int = 1) -> Token { tokens[min(p + k, tokens.count - 1)] }
  private func isPunct(_ s: String) -> Bool { t.kind == .punct && t.text == s }
  private func isWord(_ s: String) -> Bool { t.kind == .ident && t.text == s }
  private mutating func advance() { if p < tokens.count - 1 { p += 1 } }
  private mutating func take(_ s: String) -> Bool { if t.kind == .punct || t.kind == .ident, t.text == s { advance(); return true }; return false }
  private mutating func need(_ s: String) throws { guard take(s) else { throw ParseProblem(message: "expected \(s) at line \(line(t.start))") } }
  private mutating func name() throws -> String {
    guard t.kind == .ident else { throw ParseProblem(message: "expected a name at line \(line(t.start))") }
    defer { advance() }
    return t.text
  }
  func line(_ index: Int) -> Int {
    var lo = 0, hi = lineStarts.count
    while lo + 1 < hi { let m = (lo + hi) / 2; if lineStarts[m] <= index { lo = m } else { hi = m } }
    return lo + 1
  }
  private func text(from a: Int, to b: Int) -> String { a < b ? String(chars[a..<b]) : "" }

  /// Index of the token closing the bracket at token `k`.
  private func closing(_ k: Int) -> Int {
    var depth = 0
    for i in k..<tokens.count where tokens[i].kind == .punct {
      switch tokens[i].text {
      case "(", "[", "{": depth += 1
      case ")", "]", "}": depth -= 1; if depth == 0 { return i }
      default: break
      }
    }
    return tokens.count - 1
  }

  // MARK: statements

  mutating func statements(until close: String?) -> [Statement] {
    var out: [Statement] = []
    while t.kind != .end {
      if let close, isPunct(close) { break }
      if take(";") { continue }
      let start = p
      let first = t
      do {
        let kind = try statement()
        if p == start { throw ParseProblem(message: "stuck") }
        // A statement ends at a separator; leftovers mean it was misread.
        guard t.kind == .end || t.newline || isPunct(";") || isPunct("}") || tokens[p - 1].text == "}" || tokens[p - 1].text == ";" else { throw ParseProblem(message: "trailing \(t.text)") }
        out.append(Statement(kind: kind, line: line(first.start), text: text(from: first.start, to: tokens[p - 1].end)))
      } catch {
        p = start
        skipStatement()
        out.append(Statement(kind: .unparsed(text(from: first.start, to: tokens[max(start, p - 1)].end)), line: line(first.start), text: text(from: first.start, to: tokens[max(start, p - 1)].end)))
      }
    }
    return out
  }

  private mutating func skipStatement() {
    var first = true
    while t.kind != .end {
      if !first, t.newline, ![".", "?.", "&&", "||", "??", "?", ":", "{"].contains(t.text) { return }
      if isPunct(";") { advance(); return }
      if isPunct("}") { if first { advance() }; return }
      first = false
      if ["(", "[", "{"].contains(t.text), t.kind == .punct { p = closing(p) }
      advance()
    }
  }

  private mutating func block() throws -> [Statement] {
    try need("{")
    let saved = noTrailingClosure
    noTrailingClosure = 0
    defer { noTrailingClosure = saved }
    let body = statements(until: "}")
    try need("}")
    return body
  }
  private mutating func blockOrStatement() throws -> [Statement] {
    if isPunct("{") { return try block() }
    let first = t
    let kind = try statement()
    return [Statement(kind: kind, line: line(first.start), text: text(from: first.start, to: tokens[p - 1].end))]
  }

  private static let modifiers: Set<String> = ["public", "private", "protected", "internal", "fileprivate", "open", "override", "final", "static", "class", "lazy",
                                               "mutating", "nonisolated", "required", "convenience", "readonly", "abstract", "declare", "export", "default", "async", "weak", "unowned", "indirect"]
  private static let typeWords: Set<String> = ["class", "struct", "enum", "extension", "protocol", "actor", "interface"]

  private mutating func statement() throws -> Statement.Kind {
    if isPunct("{"), language == .js { return .block(try block()) }
    if t.kind == .ident {
      // modifiers in front of a declaration
      var k = 0, isStatic = false
      while Self.modifiers.contains(peek(k).text), peek(k).kind == .ident {
        let next = peek(k + 1)
        if peek(k).text == "class", next.kind == .ident, !Self.modifiers.contains(next.text), !["func", "var", "let"].contains(next.text) { break }
        if peek(k).text == "async", next.text == "(" || next.text == "=>" { break }
        if next.kind == .punct, next.text == "(" { // private(set), or a call of something named like a modifier
          guard tokens[min(closing(p + k + 1) + 1, tokens.count - 1)].kind == .ident, language == .swift else { break }
          k = closing(p + k + 1) + 1 - p
          continue
        }
        if next.kind != .ident && !["{", "[", "*"].contains(next.text) { break }
        if peek(k).text == "static" || peek(k).text == "class" { isStatic = true }
        k += 1
      }
      let word = peek(k).text
      let declares = Self.typeWords.contains(word) && peek(k + 1).kind == .ident || ["func", "function", "var", "let", "const", "import", "typealias"].contains(word)
        || word == "type" && language == .js && peek(k + 1).kind == .ident || word == "init" && language == .swift && k > 0
      if k > 0, !declares, language == .js, peek(k - 1).text == "default" {         // export default <expression>
        p += k
        return .declare(names: ["default"], destructured: false, value: try expression(), type: nil)
      }
      if k > 0, !declares, language == .js, t.text == "export" { throw ParseProblem(message: "re-export") }
      if k > 0, declares {
        let isDefault = (0..<k).contains { peek($0).text == "default" }
        p += k
        let kind = try statement()
        switch kind {
        case let .function(f): f.isStatic = isStatic; f.isDefault = isDefault
        case let .type(d): d.isDefault = isDefault
        default: break
        }
        return kind
      }
      switch t.text {
      case "import":
        if language == .swift { advance(); while !t.newline, t.kind != .end { advance() }; return .block([]) }
        return try importStatement()
      case "let", "var", "const": return try declaration()
      case "return":
        advance()
        if t.newline || isPunct("}") || isPunct(";") || t.kind == .end { return .ret(nil) }
        return .ret(try expression())
      case "break", "continue", "fallthrough": advance(); if t.kind == .ident, !t.newline { advance() }; return .leave
      case "if", "guard": return try conditional()
      case "for" where peek().text != ".": return try loop()
      case "switch" where language == .swift || peek().text == "(": return try choice()
      case "func", "function":
        advance()
        _ = take("*")
        let n = t.kind == .ident || t.kind == .punct && language == .swift && t.text != "(" ? t.text : ""
        if !n.isEmpty { advance() }
        return .function(try function(named: n))
      case "class", "struct", "enum", "extension", "protocol", "actor", "interface": if peek().kind == .ident || t.text == "class" && language == .js { return try typeDeclaration() }
      case "type" where language == .js && peek().kind == .ident && peek(2).text == "=", "typealias":
        advance(); _ = try name()
        try need("=")
        _ = try type()
        return .block([])
      case "do" where peek().text == "{":
        advance()
        let body = try block()
        if language == .js { try need("while"); _ = try expression(); throw ParseProblem(message: "do-while") }
        while take("catch") { while !isPunct("{"), t.kind != .end { advance() }; _ = try block() }
        return .block(body)
      case "try" where language == .js && peek().text == "{":
        advance()
        let body = try block()
        var rescued = false
        if take("catch") { if isPunct("(") { p = closing(p) + 1 }; rescued = !(try block()).isEmpty }
        if take("finally") { rescued = !(try block()).isEmpty || rescued }
        if rescued { throw ParseProblem(message: "try/catch") }
        return .block(body)
      case "defer", "while", "repeat", "throw", "#if": throw ParseProblem(message: "\(t.text) statement")
      default: break
      }
    }
    return .expr(try expression())
  }

  private mutating func importStatement() throws -> Statement.Kind {
    advance()
    if t.kind == .string { let s = t; advance(); return .declare(names: [], destructured: false, value: .string(s.parts), type: "import") }
    if isWord("type") , peek().text != "from" { advance() }
    // Each name as "exported local"; a namespace import exports `*`.
    var names: [String] = [], braces = false
    while !isWord("from"), t.kind != .end, !isPunct(";") {
      if isPunct("{") { braces = true } else if t.kind == .ident || isPunct("*") {
        let exported = braces ? t.text : isPunct("*") ? "*" : "default"
        if peek().text == "as" { advance(); advance() }
        names.append("\(exported) \(t.text)")
      }
      advance()
    }
    try need("from")
    guard t.kind == .string else { throw ParseProblem(message: "import") }
    let s = t
    advance()
    return .declare(names: names, destructured: false, value: .string(s.parts), type: "import")
  }

  private mutating func declaration() throws -> Statement.Kind {
    advance()
    var names: [String] = [], destructured = false
    if isPunct("{") || isPunct("[") || isPunct("(") {
      destructured = true
      let end = closing(p)
      advance()
      while p < end { if t.kind == .ident { names.append(t.text) }; if isPunct(":") || isPunct("=") { throw ParseProblem(message: "pattern") }; advance() }
      advance()
    } else { names = [try name()] }
    var typeName: String?
    if take(":") { typeName = try type() }
    if language == .swift, isPunct("{") {           // a computed property
      let f = FunctionDecl(name: names[0], params: [], body: try accessor())
      f.isGetter = true
      return .function(f)
    }
    guard take("=") else { return .declare(names: names, destructured: destructured, value: nil, type: typeName) }
    let value = try expression()
    if language == .swift, isPunct("{"), !t.newline { p = closing(p) + 1 }      // willSet/didSet
    if isPunct(",") {     // several declarations: keep the first, refuse the rest rather than lose them
      throw ParseProblem(message: "several declarations")
    }
    return .declare(names: names, destructured: destructured, value: value, type: typeName)
  }

  /// `{ get { … } set { … } }` or `{ … }`
  private mutating func accessor() throws -> [Statement] {
    if peek().text == "get", peek(2).text == "{" || peek(2).text == "throws" || peek(2).text == "async" {
      let end = closing(p)
      advance(); advance()
      while !isPunct("{") { advance() }
      let body = try block()
      p = end + 1
      return body
    }
    if ["get", "set"].contains(peek().text), peek(2).text == "}" || peek(2).text == "set" { p = closing(p) + 1; return [] }   // protocol requirement
    return try block()
  }

  private mutating func conditional() throws -> Statement.Kind {
    let isGuard = t.text == "guard"
    advance()
    var conditions: [Condition] = []
    if language == .js {
      try need("(")
      conditions = [.test(try expression())]
      try need(")")
    } else {
      noTrailingClosure += 1
      defer { noTrailingClosure -= 1 }
      repeat {
        if isWord("let") || isWord("var") {
          advance()
          let n = try name()
          if take(":") { _ = try type() }
          conditions.append(.bind(n, take("=") ? try expression() : .ident(n)))
        } else if isWord("case") || isPunct("#") || isWord("#available") { throw ParseProblem(message: "pattern condition") }
        else { conditions.append(.test(try expression())) }
      } while take(",")
    }
    if isGuard {
      try need("else")
      return .branch(conditions: conditions, then: [], otherwise: try block(), isGuard: true)
    }
    let then = try blockOrStatement()
    _ = language == .js && take(";")
    var otherwise: [Statement] = []
    if take("else") { otherwise = try blockOrStatement() }
    return .branch(conditions: conditions, then: then, otherwise: otherwise, isGuard: false)
  }

  private mutating func loop() throws -> Statement.Kind {
    advance()
    _ = take("await")
    let parens = language == .js
    if parens { try need("(") }
    if parens { guard take("const") || take("let") || take("var") else { throw ParseProblem(message: "loop") } }
    let n = try name()
    guard take(parens ? "of" : "in") else { throw ParseProblem(message: "counting loop") }
    noTrailingClosure += 1
    let over: Expr
    do { defer { noTrailingClosure -= 1 }; over = try expression() }
    if parens { try need(")") }
    if isWord("where") { throw ParseProblem(message: "filtered loop") }
    return .loop(name: n, over: over, body: try blockOrStatement())
  }

  private mutating func choice() throws -> Statement.Kind {
    advance()
    noTrailingClosure += 1
    let subject: Expr
    do { defer { noTrailingClosure -= 1 }; subject = try expression() }
    try need("{")
    var cases: [(patterns: [Expr], isDefault: Bool, body: [Statement])] = []
    while !isPunct("}"), t.kind != .end {
      var patterns: [Expr] = [], isDefault = false
      if take("default") { isDefault = true } else {
        try need("case")
        repeat { patterns.append(isWord("let") || isWord("is") ? try { throw ParseProblem(message: "pattern") }() : try expression()) } while take(",")
      }
      try need(":")
      var body: [Statement] = []
      while !isWord("case"), !isWord("default"), !isPunct("}"), t.kind != .end {
        let first = t
        let kind = try statement()
        _ = take(";")
        body.append(Statement(kind: kind, line: line(first.start), text: text(from: first.start, to: tokens[p - 1].end)))
      }
      cases.append((patterns, isDefault, body))
    }
    try need("}")
    return .choose(subject, cases)
  }

  // MARK: functions and types

  private mutating func function(named n: String) throws -> FunctionDecl {
    if isPunct("<") { skipGenerics() }
    guard isPunct("(") else { throw ParseProblem(message: "parameters") }
    let params = try parameters()
    if language == .js { if take(":") { _ = try type() } } else {
      while ["async", "throws", "rethrows"].contains(t.text), t.kind == .ident { advance() }
      if take("->") { _ = try type() }
      if isWord("where") { while !isPunct("{"), !t.newline { advance() } }
    }
    guard isPunct("{") else { return FunctionDecl(name: n, params: params, body: []) }       // overload or requirement
    return FunctionDecl(name: n, params: params, body: try block())
  }

  private mutating func parameters() throws -> [Parameter] {
    try need("(")
    let saved = noTrailingClosure
    noTrailingClosure = 0
    defer { noTrailingClosure = saved }
    var out: [Parameter] = []
    while !isPunct(")") {
      _ = take("...")
      while language == .js, ["public", "private", "protected", "readonly"].contains(t.text), peek().kind == .ident { advance() }
      var q = Parameter(label: nil, name: "", keys: nil, fallback: nil, type: nil)
      if language == .js, isPunct("{") {
        let end = closing(p)
        var keys: [String] = []
        advance()
        while p < end {
          if t.kind == .ident, ["{", ","].contains(tokens[p - 1].text) { keys.append(t.text) }
          if isPunct(":") || isPunct("...") { throw ParseProblem(message: "renamed parameter") }
          if take("=") { _ = try expression() } else { advance() }
        }
        advance()
        q.keys = keys
      } else {
        q.name = try name()
        q.label = q.name
        if language == .swift, t.kind == .ident { q.label = q.name == "_" ? nil : q.name; q.name = try name() }
        if language == .js { q.label = nil; _ = take("?") }
      }
      if take(":") { q.type = try type(); _ = take("...") }
      if take("=") { q.fallback = try expression() }
      out.append(q)
      if !take(",") { break }
    }
    try need(")")
    return out
  }

  private mutating func typeDeclaration() throws -> Statement.Kind {
    let d = TypeDecl(name: "", kind: t.text)
    advance()
    if t.kind == .ident, t.text != "extends" {
      d.name = try name()
      while take(".") { d.name += "." + (try name()) }
    }
    if isPunct("<") { skipGenerics() }
    if take(":") || take("extends") {
      repeat {
        if let parent = try type() { d.inherits.append(parent) }
      } while take(",") || take("&")
    }
    while !isPunct("{"), t.kind != .end { advance() }     // implements …, where …
    if d.kind == "interface" { p = closing(p) + 1; return .block([]) }
    try need("{")
    while !isPunct("}"), t.kind != .end {
      if take(";") { continue }
      let start = p
      do { try member(of: d) } catch { p = start; skipStatement() }
      if p == start { advance() }
    }
    try need("}")
    return .type(d)
  }

  private mutating func member(of d: TypeDecl) throws {
    var isStatic = false
    while Self.modifiers.contains(t.text), t.kind == .ident {
      let next = peek()
      if next.kind == .punct, next.text == "(" {
        guard language == .swift else { break }        // a JS method that happens to be called `open`, `default`, …
        advance(); p = closing(p) + 1
        continue
      }
      if next.kind == .punct, ["=", ":", ";", "?"].contains(next.text) { break }
      if t.text == "class", next.kind == .ident, !["func", "var", "let", "override", "final"].contains(next.text) { break }
      if t.text == "static" || t.text == "class" { isStatic = true }
      advance()
    }
    if language == .swift {
      if isWord("case") {
        advance()
        repeat {
          let n = try name()
          if isPunct("(") { p = closing(p) + 1 }
          d.cases.append((n, take("=") ? try expression() : nil))
        } while take(",")
        return
      }
      if isWord("init") || isWord("deinit") || isWord("subscript") {
        let n = t.text
        advance()
        _ = take("?") || take("!")
        let f: FunctionDecl
        if n == "deinit" { f = FunctionDecl(name: n, params: [], body: try block()) } else { f = try function(named: n) }
        if n == "init" { d.functions.append(f) }
        return
      }
      switch try statement() {
      case let .function(f): f.isStatic = isStatic || f.isStatic; d.functions.append(f)
      case let .type(x): d.types.append(x)
      case let .declare(names, _, value, type, ) where names.count == 1: d.properties.append((names[0], value, isStatic, type))
      default: break
      }
      return
    }
    // JavaScript: get x() {…}, set x(v) {…}, name(…) {…}, name: T = value
    if ["get", "set"].contains(t.text), peek().kind == .ident {
      let isGet = t.text == "get"
      advance()
      let f = try function(named: try name())
      f.isGetter = true; f.isStatic = isStatic
      if isGet { d.functions.append(f) }
      return
    }
    _ = take("*")
    if isPunct("#") { advance() }
    let n = try name()
    if isPunct("(") || isPunct("<") {
      let f = try function(named: n)
      f.isStatic = isStatic
      if !f.body.isEmpty || !d.functions.contains(where: { $0.name == n }) { d.functions.append(f) }
      return
    }
    _ = take("?") || take("!")
    var typeName: String?
    if take(":") { typeName = try type() }
    d.properties.append((n, take("=") ? try expression() : nil, isStatic, typeName))
  }

  // MARK: types (skipped, the first name is kept)

  private mutating func skipGenerics() {
    var depth = 0
    while t.kind != .end {
      if isPunct("<") { depth += 1 } else if isPunct(">") { depth -= 1; if depth == 0 { advance(); return } }
      advance()
    }
  }

  @discardableResult private mutating func type() throws -> String? {
    var found: String?
    while true {
      while ["some", "any", "inout", "keyof", "typeof", "readonly", "unique", "borrowing", "sending"].contains(t.text), peek().kind == .ident || peek().text == "[" { advance() }
      if isPunct("(") || isPunct("[") || isPunct("{") && language == .js { p = closing(p) + 1 }
      else if t.kind == .string || t.kind == .number { advance() }
      else {
        var n = try name()
        while isPunct("."), peek().kind == .ident { advance(); n += "." + (try name()) }
        found = found ?? n
      }
      if isPunct("<") { skipGenerics() }
      while isPunct("[") && !t.newline && language == .js { p = closing(p) + 1 }
      while isPunct("?") && language == .swift || isPunct("!") { advance() }
      while ["throws", "async"].contains(t.text) && language == .swift { advance() }
      if isPunct("|") || isPunct("&") || isPunct("->") || isPunct("=>") { advance(); continue }
      if language == .js, isWord("is") { advance(); continue }
      return found
    }
  }

  // MARK: expressions

  private static let precedence: [String: Int] = ["??": 2, "||": 3, "&&": 4, "==": 6, "!=": 6, "===": 6, "!==": 6, "<": 7, ">": 7, "<=": 7, ">=": 7, "...": 8, "..<": 8,
                                                  "+": 9, "-": 9, "*": 10, "/": 10, "%": 10, "**": 11, "&": 10, "|": 9]

  mutating func expression() throws -> Expr {
    let left = try ternary()
    if t.kind == .punct, ["=", "+=", "-=", "*=", "/=", "??=", "||=", "&&="].contains(t.text) {
      let op = t.text
      advance()
      return .assign(op, left, try expression())
    }
    return left
  }

  private mutating func ternary() throws -> Expr {
    let c = try binary(0)
    if isPunct("?"), t.spaced || t.newline || language == .js {
      advance()
      let a = try expression()
      try need(":")
      return .ternary(c, a, try expression())
    }
    return c
  }

  private mutating func binary(_ minimum: Int) throws -> Expr {
    var left = try unary()
    while true {
      if t.kind == .ident, ["as", "is", "satisfies", "instanceof"].contains(t.text), !t.newline || language == .swift {
        let word = t.text
        advance()
        _ = take("?") || take("!")
        _ = word == "as" && take("const") ? nil : try type()
        if word == "is" || word == "instanceof" { left = .other("type check") }
        continue
      }
      if language == .js, isWord("in") { advance(); _ = try unary(); left = .other("a property test"); continue }
      guard t.kind == .punct, let level = Self.precedence[t.text], level >= minimum else { return left }
      if t.newline, ["-", "+", "*", "<", "/", "&"].contains(t.text), language == .swift || t.text == "*" { return left }
      let op = t.text
      advance()
      let right = try binary(level + (op == "??" || op == "**" ? 0 : 1))
      left = .binary(op, left, right)
    }
  }

  private mutating func unary() throws -> Expr {
    if t.kind == .punct, ["!", "-", "+", "&", "~", "++", "--", "..."].contains(t.text) {
      let op = t.text
      advance()
      let x = try unary()
      if op == "-", case let .number(n) = x { return .number(-n) }
      return op == "&" || op == "+" || op == "..." ? x : .unary(op, x)
    }
    if t.kind == .ident {
      switch t.text {
      case "await": advance(); return try unary()
      case "try": advance(); _ = take("?") || take("!"); return try expression()
      case "typeof", "void", "delete": let w = t.text; advance(); _ = try unary(); return .other(w)
      case "new" where language == .js:
        advance()
        return try postfix()
      case "async" where language == .js && !(peek().kind == .punct && peek().text != "("):
        if peek().text == "function" || peek().kind == .ident && peek(2).text == "=>" || peek().text == "(" && isArrow(p + 1) { advance() }
      default: break
      }
    }
    return try postfix()
  }

  /// Is the parenthesis at token `k` the parameter list of an arrow function?
  private func isArrow(_ k: Int) -> Bool {
    guard language == .js, tokens[k].text == "(" else { return false }
    var i = closing(k) + 1
    guard i < tokens.count else { return false }
    if tokens[i].text == "=>" { return true }
    guard tokens[i].text == ":" else { return false }
    while i < tokens.count, !tokens[i].newline || tokens[i].text == "=>" {
      if tokens[i].text == "=>" { return true }
      if ["{", "(", "["].contains(tokens[i].text) { i = closing(i) } else if [",", ";", ")", "}"].contains(tokens[i].text) { return false }
      i += 1
    }
    return false
  }

  private mutating func arrow(_ params: [Parameter]) throws -> Expr {
    try need("=>")
    if isPunct("{") { return .closure(FunctionDecl(name: "", params: params, body: try block())) }
    let first = t
    let x = try expression()
    return .closure(FunctionDecl(name: "", params: params, body: [Statement(kind: .ret(x), line: line(first.start), text: text(from: first.start, to: tokens[p - 1].end))]))
  }

  private mutating func primary() throws -> Expr {
    let here = t
    switch t.kind {
    case .string: advance(); return .string(here.parts)
    case .regex: advance(); return .other(here.text)
    case .number:
      advance()
      return Double(here.text).map(Expr.number) ?? .other(here.text)
    case .ident:
      if language == .js {
        if peek().text == "=>", peek().kind == .punct { let n = try name(); return try arrow([Parameter(label: nil, name: n, keys: nil, fallback: nil, type: nil)]) }
        if here.text == "function" { advance(); let n = t.kind == .ident ? try name() : ""; return .closure(try function(named: n)) }
      }
      if ["class", "struct", "if", "else", "for", "while", "switch", "return", "in", "case"].contains(here.text) { throw ParseProblem(message: "\(here.text) in an expression") }
      advance()
      switch here.text {
      case "true": return .bool(true)
      case "false": return .bool(false)
      case "nil", "null", "undefined": return .null
      default: return .ident(here.text)
      }
    case .punct:
      switch here.text {
      case "(":
        if isArrow(p) {
          let params = try parameters()
          if take(":") { _ = try type() }
          return try arrow(params)
        }
        advance()
        let saved = noTrailingClosure
        noTrailingClosure = 0
        defer { noTrailingClosure = saved }
        let x = try expression()
        if take(",") { throw ParseProblem(message: "tuple") }
        try need(")")
        return x
      case "[":
        let end = closing(p)
        advance()
        let saved = noTrailingClosure
        noTrailingClosure = 0
        defer { noTrailingClosure = saved }
        if take(":") { p = end + 1; return .object([]) }
        var list: [Expr] = [], pairs: [(key: String, value: Expr)] = []
        while !isPunct("]") {
          let x = try expression()
          if language == .swift, take(":") {
            let v = try expression()
            if case let .string(parts) = x, parts.count == 1, case let .text(k) = parts[0] { pairs.append((k, v)) } else { pairs.append(("?", v)) }
          } else { list.append(x) }
          if !take(",") { break }
        }
        try need("]")
        return pairs.isEmpty ? .array(list) : .object(pairs)
      case "{": return language == .js ? try objectLiteral() : try swiftClosure()
      case "." where language == .swift:
        advance()
        return .implicitMember(try name())
      default: throw ParseProblem(message: "unexpected \(here.text) at line \(line(here.start))")
      }
    case .end: throw ParseProblem(message: "unexpected end")
    }
  }

  private mutating func objectLiteral() throws -> Expr {
    try need("{")
    var out: [(key: String, value: Expr)] = []
    while !isPunct("}") {
      if take("...") { out.append(("...", try expression())); if !take(",") { break }; continue }
      var key = ""
      if t.kind == .string, t.parts.count == 1, case let .text(s) = t.parts[0] { key = s; advance() }
      else if t.kind == .number { key = t.text; advance() }
      else if isPunct("[") { p = closing(p) + 1; key = "?" }
      else {
        if isWord("async"), peek().kind == .ident { advance() }
        key = try name()
      }
      if take(":") { out.append((key, try expression())) }
      else if isPunct("(") { out.append((key, .closure(try function(named: key)))) }
      else { out.append((key, .ident(key))) }
      if !take(",") { break }
    }
    try need("}")
    return .object(out)
  }

  private mutating func swiftClosure() throws -> Expr {
    let end = closing(p)
    advance()
    // `{ [weak self] a, b in`: everything up to `in` on the first line
    var k = p, inAt: Int?
    while k < end {
      let x = tokens[k]
      if x.kind == .ident, x.text == "in" { inAt = k; break }
      if x.newline, k > p { break }
      if x.kind == .punct, ["(", "["].contains(x.text) { k = closing(k) + 1; continue }
      if x.kind == .string || x.kind == .punct && ![",", ":", "->", "?", ".", "<", ">", "!"].contains(x.text) { break }
      k += 1
    }
    var params: [Parameter] = []
    if let inAt {
      while p < inAt {
        if isPunct("[") { p = closing(p) + 1; continue }
        if isPunct("->") { break }
        if take(":") { _ = try type(); continue }
        if t.kind == .ident { params.append(Parameter(label: nil, name: t.text, keys: nil, fallback: nil, type: nil)) }
        advance()
      }
      p = inAt + 1
    }
    let saved = noTrailingClosure
    noTrailingClosure = 0
    defer { noTrailingClosure = saved }
    let body = statements(until: "}")
    try need("}")
    let f = FunctionDecl(name: "", params: params, body: body)
    f.usesShorthand = inAt == nil
    return .closure(f)
  }

  private mutating func arguments(_ close: String) throws -> [Argument] {
    advance()
    let saved = noTrailingClosure
    noTrailingClosure = 0
    defer { noTrailingClosure = saved }
    var out: [Argument] = []
    while !isPunct(close) {
      var label: String?
      if language == .swift, t.kind == .ident, peek().text == ":", peek().kind == .punct { label = t.text; advance(); advance() }
      out.append(Argument(label: label, value: try expression()))
      if !take(",") { break }
    }
    try need(close)
    return out
  }

  private mutating func postfix() throws -> Expr {
    var x = try primary()
    while true {
      if t.kind == .punct {
        switch t.text {
        case ".", "?.":
          // `.x` at the start of a line continues a chain
          let optionalCall = t.text == "?." && (peek().text == "(" || peek().text == "[")
          advance()
          if optionalCall { continue }
          if t.kind == .number { x = .member(x, t.text); advance() } else { _ = take("#"); x = .member(x, try name()) }
          continue
        case "(" where !t.newline:
          x = .call(x, try arguments(")"))
          continue
        case "[" where !t.newline:
          x = .index(x, try arguments("]"))
          continue
        case "{" where language == .swift && noTrailingClosure == 0 && !t.newline && closureMayFollow(x):
          let c = Argument(label: nil, value: try swiftClosure())
          if case let .call(f, args) = x { x = .call(f, args + [c]) } else { x = .call(x, [c]) }
          while t.kind == .ident, peek().text == ":", peek(2).text == "{", !t.newline { let l = t.text; advance(); advance(); let c = Argument(label: l, value: try swiftClosure()); if case let .call(f, a) = x { x = .call(f, a + [c]) } }
          continue
        case "!" where language == .swift && !t.spaced, "!" where language == .js && !t.newline:
          advance()
          continue
        case "?" where language == .swift && !t.spaced && [".", "[", "("].contains(peek().text):
          advance()
          continue
        case "<" where !t.spaced:       // foo<T>(…)
          var k = p, depth = 0
          while k < tokens.count {
            let y = tokens[k]
            if y.text == "<" { depth += 1 } else if y.text == ">" { depth -= 1; if depth == 0 { break } }
            else if y.kind != .ident, ![",", ".", "[", "]", "|", "?"].contains(y.text) { return x }
            k += 1
          }
          guard k + 1 < tokens.count, tokens[k + 1].text == "(" else { return x }
          p = k + 1
          continue
        case "++", "--": return .other(t.text)
        default: return x
        }
      }
      return x
    }
  }
  private func closureMayFollow(_ x: Expr) -> Bool {
    switch x { case .call, .ident, .member: return true; default: return false }
  }
}
