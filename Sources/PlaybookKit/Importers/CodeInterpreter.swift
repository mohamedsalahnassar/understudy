// Follows test code through page objects, robots and helpers, and reports the UI steps it performs.
// It knows nothing about a UI framework: `Host` supplies `$`, `expect`, `XCUIApplication` and friends.
// Whatever it cannot evaluate becomes a TODO on the source step; it never invents a step.
import Foundation

struct UIElementRef {
  enum Kind { case id, text, alert, any }
  var kind: Kind
  var name: String
  var role: String?                 // button, text, field, tab, switch, screen
  var rest: [String] = []           // parts of the selector a step cannot say
  var unusable: String?             // why no step can name it
}

indirect enum UICondition {
  case exists(UIElementRef, Bool)
  case text(UIElementRef, String, exact: Bool, Bool)
  case keyboard
  case all([UICondition])
  case other(String)

  var negated: UICondition {
    switch self {
    case let .exists(e, v): return .exists(e, !v)
    case let .text(e, s, x, v): return .text(e, s, exact: x, !v)
    case .keyboard: return .keyboard
    case let .all(c): return c.count == 1 ? .all([c[0].negated]) : .other("not all of several conditions")
    case let .other(s): return .other("not " + s)
    }
  }
}

final class Scope {
  var values: [String: Value] = [:]
  let parent: Scope?
  init(_ parent: Scope?) { self.parent = parent }
  func find(_ n: String) -> Value? { var s: Scope? = self; while let x = s { if let v = x.values[n] { return v }; s = x.parent }; return nil }
  func assign(_ n: String, _ v: Value) -> Bool {
    var s: Scope? = self
    while let x = s { if x.values[n] != nil { x.values[n] = v; return true }; s = x.parent }
    return false
  }
}

final class Instance {
  let type: TypeDecl, scope: Scope
  var fields: [String: Value] = [:]
  var pending = Set<String>()
  init(_ t: TypeDecl, _ s: Scope) { type = t; scope = s }
}

indirect enum Value {
  case undefined
  case unknown(String)
  case string(String), number(Double), bool(Bool)
  case array([Value]), object([String: Value])
  case type(TypeDecl, Scope)
  case instance(Instance)
  case function(FunctionDecl, Scope, me: Value?)
  case enumCase(String, TypeDecl?, Scope?)
  case element(UIElementRef)
  case textOf(UIElementRef)
  case condition(UICondition)
  case host(String, [Value])          // something the host knows: "driver", "expect", …

  var text: String? {
    switch self {
    case let .string(s): return s
    case let .number(n): return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
    case let .bool(b): return String(b)
    default: return nil
    }
  }
  var truth: Bool? {
    switch self {
    case let .bool(b): return b
    case .undefined: return false
    case let .string(s): return !s.isEmpty
    case let .number(n): return n != 0
    case .unknown, .condition: return nil
    default: return true
    }
  }
}

struct CallArguments {
  var list: [(label: String?, value: Value)]
  init(_ l: [(label: String?, value: Value)] = []) { list = l }
  subscript(_ i: Int) -> Value? { i < list.count ? list[i].value : nil }
  subscript(_ l: String) -> Value? { list.first { $0.label == l }?.value }
  var count: Int { list.count }
}

protocol Host: AnyObject {
  /// A name the code did not define.
  func global(_ name: String) -> Value?
  /// A call on a host value, or of a global function (`receiver` nil). nil = not known.
  func call(_ receiver: Value?, _ name: String, _ args: CallArguments, _ i: Interpreter) -> Value?
  func member(_ receiver: Value, _ name: String, _ i: Interpreter) -> Value?
  func index(_ receiver: Value, _ args: CallArguments, _ i: Interpreter) -> Value?
  /// Assignment to a member of a host value. false = not known.
  func assign(_ receiver: Value, _ name: String, _ value: Value, _ i: Interpreter) -> Bool
  func compare(_ a: Value, _ b: Value) -> Value?
  /// User code can extend host types (`extension XCUIElement`).
  func typeName(_ v: Value) -> String?
  /// A failing branch: `else { XCTFail() }`.
  func fails(_ body: [Statement]) -> Bool
}

final class Interpreter {
  let language: CodeLanguage
  let builder: DraftBuilder
  unowned let host: Host
  /// Swift types by name, with extensions merged.
  var types: [String: TypeDecl] = [:]
  let globals = Scope(nil)
  private(set) var pieces: [ImportPiece] = []
  private var depth = 0, budget = 60_000
  private var running: [FunctionDecl] = []
  private var alertText: String?, alertWait: Int?
  private let labels: AppLabels?
  /// Names of the page objects whose methods are running, innermost last.
  private(set) var callers: [String] = []

  init(_ l: CodeLanguage, _ b: DraftBuilder, _ h: Host, labels: AppLabels? = nil) { language = l; builder = b; host = h; self.labels = labels }

  enum Flow { case next, ret(Value), leave }

  // MARK: source steps

  /// Runs a test body, one entry per statement.
  func record(_ body: [Statement], of function: FunctionDecl? = nil, in scope: Scope, me: Value?, file: String, into s: inout DraftBuilder.Scenario) {
    if let function { running.append(function) }
    defer { if function != nil { running.removeLast() } }
    for st in body {
      if case let .block(b) = st.kind, b.isEmpty { continue }
      let start = pieces.count
      budget = 60_000
      let flow = run(st, scope, me)
      var found = Array(pieces[start...])
      if found.isEmpty { found = [.runtime("test data or a helper: no step of its own")] }
      s.entries.append(.init(source: st.text, location: "\(file):\(st.line)", pieces: found))
      // Pieces already handed over must not be edited later, except an alert wait that a later check completes.
      if let w = alertWait, w >= start { pendingAlert = (s.entries.count - 1, w - start) }
      alertWait = nil
      if case .ret = flow { break }
      if case .leave = flow { break }
    }
  }
  private var pendingAlert: (entry: Int, piece: Int)?

  /// "wait for the alert" followed by "its text contains X": the second says both.
  func settleAlerts(_ s: inout DraftBuilder.Scenario) {
    for (e, p) in covered where e < s.entries.count && p < s.entries[e].pieces.count { s.entries[e].pieces[p] = .runtime("covered by the next check of the alert's text") }
    covered = []; pendingAlert = nil; alertWait = nil; alertText = nil
  }
  private var covered: [(Int, Int)] = []

  func emit(_ p: ImportPiece) { pieces.append(p) }
  func todo(_ s: String, check: Bool = false) {
    let p = ImportPiece.todo(s, check: check)
    if pieces.last != p { pieces.append(p) }
  }

  // MARK: user actions and checks, shared by the hosts

  private func target(_ e: UIElementRef, tap: Bool = false, check: Bool = false) -> String? {
    if let why = e.unusable { todo(why, check: check); return nil }
    if e.kind == .alert { todo("the element is a system alert without a name", check: check); return nil }
    var name = e.name
    if e.kind == .id, e.role != "field", let l = labels?.label(for: name) { name = l }
    guard let q = builder.quoted(name) else { todo("a step cannot quote this text: \(name)", check: check); return nil }
    return q
  }
  private func extras(_ e: UIElementRef, check: Bool = false) { e.rest.forEach { todo($0, check: check) } }

  private var filled: String?       // the field last typed into; `typeText` appends to it

  func tap(_ e: UIElementRef) {
    if filled != e.name { filled = nil }
    guard let q = target(e) else { return }
    emit(.step(.action, e.role == "tab" ? "I tap the \(q) tab" : "I tap \(q)"))
    extras(e)
  }
  func type(_ e: UIElementRef, _ value: Value?, replacing: Bool = true) {
    var e = e
    e.role = "field"
    guard let q = target(e) else { return }
    guard let text = value?.text else { todo("the text to enter is computed: \(describe(value))"); return }
    if DraftBuilder.namesASecret(e.name) { builder.secret(text, hint: e.name) }
    guard let v = builder.quoted(text) else { todo("a step cannot quote this text: \(text)"); return }
    emit(.step(.action, "I enter \(v) into the \(q) field"))
    if !replacing, filled == e.name { todo("adds to the text typed before; the step replaces it") }
    filled = e.name
    extras(e)
  }
  func clear(_ e: UIElementRef) {
    var e = e
    e.role = "field"
    filled = nil
    if let q = target(e) { emit(.step(.action, "I clear the \(q) field")); extras(e) }
  }

  private static func looksLikeId(_ s: String) -> Bool { !s.contains(" ") && s.range(of: "[-_./]|[a-z][A-Z]", options: .regularExpression) != nil }

  func check(_ c: UICondition) {
    switch c {
    case let .exists(e, seen):
      if e.kind == .alert {
        if seen {
          if let t = alertText, let q = builder.quoted(t) {
            emit(.step(.outcome, "I should see \(q)"))
            todo("an alert appears: the step expects the text of the alert checked before, confirm it is the same one", check: true)
          } else { alertWait = pieces.count; emit(.todo("an alert appears: name a text it shows", check: true)) }
        } else if let t = alertText, let q = builder.quoted(t) { emit(.step(.outcome, "I should not see \(q)")) }
        else { todo("no alert is shown: name a text of the alert that must not appear", check: true) }
        return
      }
      guard let q = target(e, check: true) else { return }
      if seen, e.role == "screen" || e.kind == .id && e.name.range(of: "[-_ ]screen$", options: [.regularExpression, .caseInsensitive]) != nil {
        emit(.step(.outcome, "I should be on the \(q) screen"))
      } else {
        emit(.step(.outcome, seen ? "I should see \(q)" : "I should not see \(q)"))
        // An id that never reaches the accessibility tree would make this pass whatever the app does.
        if !seen, q == "\"\(e.name)\"", Self.looksLikeId(e.name) { todo("absence of an identifier: confirm the runtime sees \(e.name) while it is shown, otherwise this check always passes", check: true) }
      }
      extras(e, check: true)
    case let .text(e, text, exact, positive):
      guard let v = builder.quoted(text), !text.isEmpty || exact else { todo("a step cannot quote this text: \(text)", check: true); return }
      if e.kind == .alert {
        guard positive else { todo("the alert's text does not contain: \(text)", check: true); return }
        if let p = pendingAlert { covered.append(p); pendingAlert = nil } else if let w = alertWait { pieces[w] = .runtime("covered by the next check of the alert's text") }
        alertWait = nil
        alertText = text
        emit(.step(.outcome, "I should see \(v)"))
        if exact { todo("the source compares the alert's whole text", check: true) }
        return
      }
      guard let q = target(e, check: true) else { return }
      if positive { emit(.step(.outcome, "the \(q) should \(exact ? "be" : "contain") \(v)")) }
      else if let other = ["1": "0", "0": "1", "true": "false", "false": "true"][text] { emit(.step(.outcome, "the \(q) should \(exact ? "be" : "contain") \"\(other)\"")) }   // a switch has two states
      else { todo("an element's text must differ from: \(text)", check: true); return }
      extras(e, check: true)
    case let .all(list): list.forEach(check)
    case .keyboard: emit(.runtime("the runtime handles the keyboard"))
    case let .other(what): todo("a check without playbook form: \(what)", check: true)
    }
  }

  /// `assert(value)`, for a value that should be `expected`.
  func assert(_ v: Value, _ expected: Bool = true) {
    switch v {
    case let .condition(c): check(expected ? c : c.negated)
    case let .bool(b): if b == expected { emit(.runtime("always true here")) } else { todo("a check that always fails here", check: true) }
    default: todo("a check on a value the importer cannot follow: \(describe(v))", check: true)
    }
  }

  func describe(_ v: Value?) -> String {
    switch v {
    case let .unknown(s)?: return s
    case let .element(e)?, let .textOf(e)?: return "the element \(e.name)"
    case let .host(s, _)?: return s
    case let .enumCase(n, _, _)?: return n
    case let .condition(.other(s))?: return s
    case .condition?: return "a condition on the screen"
    case let .instance(i)?: return i.type.name
    case let .type(d, _)?: return d.name
    case nil, .undefined?: return "nothing"
    default: return v?.text ?? "a value"
    }
  }

  // MARK: statements

  func run(_ body: [Statement], _ scope: Scope, _ me: Value?) -> Flow {
    for s in body {
      let f = run(s, scope, me)
      if case .next = f { continue }
      return f
    }
    return .next
  }

  func declare(_ body: [Statement], _ scope: Scope) {
    for s in body {
      if case let .function(f) = s.kind { scope.values[f.name] = .function(f, scope, me: nil); if f.isDefault { scope.values["default"] = scope.values[f.name] } }
      if case let .type(d) = s.kind { scope.values[d.name] = .type(d, scope); if d.isDefault { scope.values["default"] = scope.values[d.name] } }
    }
  }

  private func run(_ s: Statement, _ scope: Scope, _ me: Value?) -> Flow {
    budget -= 1
    if budget < 0 { todo("too much code to follow"); return .leave }
    switch s.kind {
    case let .expr(e):
      let v = eval(e, scope, me)
      // Nothing ran and nothing is known about it: do not let it pass for a no-op.
      if case let .unknown(what) = v { todo("not understood: \(what)", check: what.range(of: "assert|expect", options: [.regularExpression, .caseInsensitive]) != nil) }
    case let .declare(names, destructured, e, type, ):
      if type == "import" { return .next }
      let v = e.map { typed(eval($0, scope, me), type) } ?? .undefined
      if destructured { for n in names { if case let .object(o) = v { scope.values[n] = o[n] ?? .undefined } else { scope.values[n] = .unknown(n) } } }
      else if let n = names.first { if n != "_" { scope.values[n] = v } }
    case let .ret(e): return .ret(e.map { eval($0, scope, me) } ?? .undefined)
    case let .branch(conditions, then, otherwise, isGuard): return branch(s, conditions, then, otherwise, isGuard, scope, me)
    case let .loop(name, over, body):
      guard case let .array(items) = eval(over, scope, me), items.count <= 30 else { todo("a loop over something the importer cannot list: \(firstLine(s.text))", check: mentionsCheck(s.text)); return .next }
      for x in items {
        let inner = Scope(scope)
        inner.values[name] = x
        let f = run(body, inner, me)
        if case .ret = f { return f }
      }
    case let .choose(subject, cases):
      let v = eval(subject, scope, me)
      for c in cases {
        if c.isDefault { return unwrap(run(c.body, Scope(scope), me)) }
        for p in c.patterns {
          switch equal(v, eval(p, scope, me)) {
          case .bool(true): return unwrap(run(c.body, Scope(scope), me))
          case .bool(false): continue
          default: todo("depends on a value the importer cannot follow: \(firstLine(s.text))", check: mentionsCheck(s.text)); return .next
          }
        }
      }
    case let .function(f): scope.values[f.name] = .function(f, scope, me: me)
    case let .type(d): scope.values[d.name] = .type(d, scope)
    case let .block(b): return run(b, Scope(scope), me)
    case .leave: return .leave
    case let .unparsed(text): todo("code the importer cannot parse: \(firstLine(text))", check: mentionsCheck(text))
    }
    return .next
  }
  private func unwrap(_ f: Flow) -> Flow { if case .leave = f { return .next }; return f }
  private func firstLine(_ s: String) -> String {
    let l = s.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
    return l.count > 100 ? String(l.prefix(97)) + "..." : l
  }
  private func mentionsCheck(_ s: String) -> Bool { s.range(of: "assert|expect|XCTFail|waitFor", options: [.regularExpression, .caseInsensitive]) != nil }

  private func branch(_ s: Statement, _ conditions: [Condition], _ then: [Statement], _ otherwise: [Statement], _ isGuard: Bool, _ outer: Scope, _ me: Value?) -> Flow {
    let scope = isGuard ? outer : Scope(outer)
    var open: [UICondition] = [], vague: [String] = [], known = true
    for c in conditions {
      let v: Value
      switch c {
      case let .test(e): v = eval(e, scope, me)
      case let .bind(n, e):
        v = eval(e, scope, me)
        scope.values[n] = v
        if case .unknown = v { vague.append(describe(v)) } else if case .undefined = v { known = false }
        continue
      }
      if case let .condition(x) = v { open.append(x) }
      else if let t = v.truth { if !t { known = false } } else { vague.append(describe(v)) }
    }
    if !known { return run(otherwise, Scope(outer), me) }
    if open.isEmpty, vague.isEmpty { return run(then, scope, me) }
    if vague.isEmpty, host.fails(otherwise) {                       // guard appears else fail
      open.forEach(check)
      return run(then, scope, me)
    }
    if vague.isEmpty, open.count == 1, otherwise.isEmpty, host.fails(then) { check(open[0].negated); return .next }
    if vague.isEmpty, open.count == 1, case .keyboard = open[0] { emit(.runtime("the runtime handles the keyboard")); return .next }
    todo("only runs under a condition: \(firstLine(s.text))", check: mentionsCheck(s.text))
    // After `guard popup.exists else { return self }` the rest of the helper is optional, so it is left to the TODO.
    if isGuard, !open.isEmpty { return run(otherwise, Scope(outer), me) }
    return .next
  }

  // MARK: expressions

  func eval(_ e: Expr, _ scope: Scope, _ me: Value?) -> Value {
    budget -= 1
    if budget < 0 { return .unknown("too much code to follow") }
    switch e {
    case let .string(parts):
      var out = ""
      for p in parts {
        switch p {
        case let .text(t): out += t
        case let .expr(x):
          let v = eval(x, scope, me)
          guard let t = v.text else { return .unknown("a text built from \(describe(v))") }
          out += t
        }
      }
      return .string(out)
    case let .number(n): return .number(n)
    case let .bool(b): return .bool(b)
    case .null: return .undefined
    case let .ident(n): return lookup(n, scope, me)
    case let .implicitMember(n): return .enumCase(n, nil, nil)
    case let .array(list): return .array(list.map { eval($0, scope, me) })
    case let .object(pairs):
      var o: [String: Value] = [:]
      for (k, x) in pairs { if k == "...", case let .object(more) = eval(x, scope, me) { o.merge(more) { $1 } } else { o[k] = eval(x, scope, me) } }
      return .object(o)
    case let .closure(f): return .function(f, scope, me: me)
    case let .member(x, n):
      if case .ident("super") = x { return superMember(n, me) ?? .unknown("super.\(n)") }
      return member(eval(x, scope, me), n)
    case let .index(x, args):
      let v = eval(x, scope, me), a = evaluate(args, scope, me)
      if case let .array(l) = v, case let .number(i)? = a[0], i >= 0, Int(i) < l.count { return l[Int(i)] }
      if case let .object(o) = v, let k = a[0]?.text { return o[k] ?? .undefined }
      return host.index(v, a, self) ?? .unknown("\(describe(v))[\(describe(a[0]))]")
    case let .unary(op, x):
      let v = eval(x, scope, me)
      if op == "!" {
        if case let .condition(c) = v { return .condition(c.negated) }
        return v.truth.map { .bool(!$0) } ?? .unknown("not \(describe(v))")
      }
      return .unknown("\(op)\(describe(v))")
    case let .binary(op, a, b): return binary(op, a, b, scope, me)
    case let .ternary(c, a, b):
      let v = eval(c, scope, me)
      if let t = v.truth { return eval(t ? a : b, scope, me) }
      return .unknown("a value that depends on \(describe(v))")
    case let .assign(op, l, r): return assign(op, l, r, scope, me)
    case let .call(f, args): return call(f, args, scope, me)
    case let .other(s): return .unknown(s)
    }
  }

  private func evaluate(_ args: [Argument], _ scope: Scope, _ me: Value?) -> CallArguments {
    CallArguments(args.map { ($0.label, eval($0.value, scope, me)) })
  }

  private func lookup(_ n: String, _ scope: Scope, _ me: Value?) -> Value {
    if let v = scope.find(n) { return v }
    if n == "this" || n == "self" { return me ?? .undefined }
    if language == .swift, let me, let v = own(me, n) { return v }
    if n == "Self", case let .instance(i)? = me { return .type(i.type, i.scope) }
    if let t = userType(n) { return t }
    if let v = globals.find(n) ?? host.global(n) { return v }
    if language == .swift, let me { switch me { case .enumCase where n != "rawValue": break; case .instance, .type: break; default: if case let v = member(me, n), !isUnknown(v) { return v } } }
    return .unknown(n)
  }

  /// A type the code defines. An extension of a framework type leaves the type to the host.
  private func userType(_ n: String) -> Value? {
    guard let d = types[n], d.kind != "extension" || host.global(n) == nil else { return nil }
    return .type(d, globals)
  }
  private func isUnknown(_ v: Value) -> Bool { if case .unknown = v { return true }; return false }

  private func binary(_ op: String, _ a: Expr, _ b: Expr, _ scope: Scope, _ me: Value?) -> Value {
    let x = eval(a, scope, me)
    if op == "??" {
      switch x { case .undefined: return eval(b, scope, me); case .unknown: return .unknown(describe(x)); default: return x }
    }
    if op == "&&", x.truth == false { return .bool(false) }
    if op == "||", x.truth == true { return x }
    let y = eval(b, scope, me)
    switch op {
    case "==", "===": return equal(x, y)
    case "!=", "!==":
      switch equal(x, y) { case let .bool(v): return .bool(!v); case let .condition(c): return .condition(c.negated); case let v: return v }
    case "&&":
      if x.truth == true { return y }
      if y.truth == true { return x }
      if case let .condition(p) = x, case let .condition(q) = y { return .condition(.all([p, q])) }
      return y.truth == false ? .bool(false) : .unknown("\(describe(x)) and \(describe(y))")
    case "||": return x.truth == false ? y : .condition(.other("either of two conditions"))
    case "+":
      if case let .number(p) = x, case let .number(q) = y { return .number(p + q) }
      if case let .array(p) = x, case let .array(q) = y { return .array(p + q) }
      if let p = x.text, let q = y.text { return .string(p + q) }
    case "-", "*", "/", "<", ">", "<=", ">=":
      if case let .number(p) = x, case let .number(q) = y {
        switch op {
        case "-": return .number(p - q)
        case "*": return .number(p * q)
        case "/": return q == 0 ? .unknown("division by zero") : .number(p / q)
        case "<": return .bool(p < q)
        case ">": return .bool(p > q)
        case "<=": return .bool(p <= q)
        default: return .bool(p >= q)
        }
      }
      if ["<", ">", "<=", ">="].contains(op) { return .condition(.other("a comparison of \(describe(x)) and \(describe(y))")) }
    case "...", "..<":
      if case let .number(p) = x, case let .number(q) = y, abs(p) < 1e6, abs(q) < 1e6 {
        let last = op == "..." ? Int(q) : Int(q) - 1
        if last - Int(p) < 100 { return .array(last < Int(p) ? [] : (Int(p)...last).map { .number(Double($0)) }) }
      }
    default: break
    }
    return .unknown("\(describe(x)) \(op) \(describe(y))")
  }

  func equal(_ a: Value, _ b: Value) -> Value {
    switch (a, b) {
    case let (.condition(c), .bool(v)), let (.bool(v), .condition(c)): return .condition(v ? c : c.negated)
    case let (.textOf(e), .string(s)), let (.string(s), .textOf(e)): return .condition(.text(e, s, exact: true, true))
    case let (.enumCase(p, _, _), .enumCase(q, _, _)): return .bool(p == q)
    case (.undefined, .undefined): return .bool(true)
    case (.unknown, _), (_, .unknown): return .unknown("\(describe(a)) == \(describe(b))")
    default:
      if let v = host.compare(a, b) { return v }
      if let p = a.text, let q = b.text { return .bool(p == q) }
      if case .undefined = a { return .bool(false) }
      if case .undefined = b { return .bool(false) }
      return .unknown("\(describe(a)) == \(describe(b))")
    }
  }

  private func assign(_ op: String, _ l: Expr, _ r: Expr, _ scope: Scope, _ me: Value?) -> Value {
    var v = eval(r, scope, me)
    if op == "+=" { v = { switch (eval(l, scope, me), v) {
      case let (.array(p), .array(q)): return .array(p + q)
      case let (a, b): if let p = a.text, let q = b.text, !(Double(p) != nil && Double(q) != nil) { return .string(p + q) }
        if case let .number(p) = a, case let .number(q) = b { return .number(p + q) }
        return .unknown("a computed value") } }()
    } else if op != "=" { v = .unknown("a computed value") }
    return store(v, l, scope, me)
  }

  private func store(_ v: Value, _ l: Expr, _ scope: Scope, _ me: Value?) -> Value {
    switch l {
    case let .ident(n):
      if n == "_" { return .undefined }
      if scope.assign(n, v) { return .undefined }
      if case let .instance(i)? = me { i.fields[n] = v } else { scope.values[n] = v }
    case let .member(x, n):
      let o = eval(x, scope, me)
      if case let .instance(i) = o { i.fields[n] = v; return .undefined }
      if !host.assign(o, n, v, self) { return .unknown("sets \(n) of \(describe(o))") }
    case let .index(x, _):
      let o = eval(x, scope, me)
      if !host.assign(o, "[]", v, self) { return .unknown("sets an entry of \(describe(o))") }
    default: return .unknown("an assignment")
    }
    return .undefined
  }

  // MARK: members

  private func merged(_ d: TypeDecl) -> TypeDecl { types[d.name] ?? d }

  /// The type, then its ancestors.
  private func lineage(_ d: TypeDecl, _ scope: Scope) -> [TypeDecl] {
    var out: [TypeDecl] = [], queue = [merged(d)], seen = Set<String>()
    while !queue.isEmpty, out.count < 12 {
      let x = queue.removeFirst()
      guard seen.insert(x.name).inserted || x.name.isEmpty else { continue }
      out.append(x)
      for p in x.inherits {
        if let y = types[p] { queue.append(y) } else if case let .type(y, _)? = scope.find(p) { queue.append(y) }
      }
    }
    return out
  }

  /// The types above the one whose method is running.
  private func ancestors(_ i: Instance) -> ArraySlice<TypeDecl> {
    let all = lineage(i.type, i.scope)
    guard let f = running.last, let at = all.firstIndex(where: { $0.functions.contains { $0 === f } }) else { return all.dropFirst() }
    return all.dropFirst(at + 1)
  }

  private func superMember(_ n: String, _ me: Value?) -> Value? {
    guard case let .instance(i)? = me else { return nil }
    for d in ancestors(i) {
      if let f = d.functions.last(where: { $0.name == n }) { return .function(f, i.scope, me: me) }
    }
    return ["setUp", "tearDown", "setUpWithError", "tearDownWithError"].contains(n) ? .function(FunctionDecl(name: n, params: [], body: []), globals, me: me) : nil
  }

  private func own(_ v: Value, _ n: String, _ args: CallArguments? = nil) -> Value? {
    func pick(_ lists: [TypeDecl], _ scope: Scope, isStatic: Bool) -> Value? {
      for d in lists {
        let named = d.functions.filter { $0.name == n && $0.isStatic == isStatic }
        if let g = named.first(where: \.isGetter) { return invoke(g, CallArguments(), scope, v) }
        if let f = best(named, args) { return .function(f, scope, me: v) }
      }
      return nil
    }
    switch v {
    case let .instance(i):
      if let x = i.fields[n] { return x }
      let all = lineage(i.type, i.scope)
      if let f = pick(all, i.scope, isStatic: false) { return f }
      for d in all {
        if let p = d.properties.first(where: { $0.name == n && !$0.isStatic }) {
          guard let x = p.value, i.pending.insert(n).inserted else { return .undefined }
          defer { i.pending.remove(n) }
          let r = typed(eval(x, i.scope, v), p.type)
          i.fields[n] = r
          return r
        }
      }
      return language == .swift ? own(.type(i.type, i.scope), n, args) : nil
    case let .type(d, scope):
      let all = lineage(d, scope)
      for x in all {
        if x.cases.contains(where: { $0.name == n }) { return .enumCase(n, x, scope) }
        if let p = x.properties.first(where: { $0.name == n && $0.isStatic }) { return p.value.map { typed(eval($0, scope, v), p.type) } ?? .undefined }
        if let t = x.types.first(where: { $0.name == n }) { return .type(types["\(x.name).\(n)"] ?? t, scope) }
      }
      if let t = types["\(d.name).\(n)"] { return .type(t, scope) }
      return pick(all, scope, isStatic: true)
    case let .enumCase(_, d?, scope):
      return pick(lineage(d, scope ?? globals), scope ?? globals, isStatic: false)
    default:
      guard let t = host.typeName(v), let d = types[t] else { return nil }
      return pick(lineage(d, globals), globals, isStatic: false)
    }
  }

  private func best(_ list: [FunctionDecl], _ args: CallArguments?) -> FunctionDecl? {
    guard let args, list.count > 1 else { return list.last(where: { !$0.body.isEmpty }) ?? list.last }
    func fits(_ f: FunctionDecl) -> Bool {
      var k = 0
      for a in args.list {
        while k < f.params.count, f.params[k].label != a.label, f.params[k].fallback != nil { k += 1 }
        guard k < f.params.count, f.params[k].label == a.label else { return false }
        k += 1
      }
      return f.params[k...].allSatisfy { $0.fallback != nil }
    }
    return list.first(where: fits) ?? list.first { $0.params.count == args.count } ?? list.last
  }

  func member(_ v: Value, _ n: String) -> Value {
    if let x = own(v, n) { return x }
    switch v {
    case let .object(o): if let x = o[n] { return x }
    case let .enumCase(name, d, scope):
      if n == "rawValue" {
        if let raw = d.flatMap({ merged($0).cases.first { $0.name == name }?.raw }) { return eval(raw, scope ?? globals, nil) }
        return .string(name)
      }
    case let .array(l):
      if n == "length" || n == "count" { return .number(Double(l.count)) }
      if n == "first" { return l.first ?? .undefined }
      if n == "last" { return l.last ?? .undefined }
      if n == "isEmpty" { return .bool(l.isEmpty) }
    case let .string(s):
      if n == "length" || n == "count" { return .number(Double(s.count)) }
      if n == "isEmpty" { return .bool(s.isEmpty) }
    case let .type(d, scope):
      if n == "allCases" { return .array(merged(d).cases.map { .enumCase($0.name, d, scope) }) }
    default: break
    }
    if let x = host.member(v, n, self) { return x }
    if case .undefined = v { return .undefined }
    return .unknown("\(describe(v)).\(n)")
  }

  // MARK: calls

  private func call(_ f: Expr, _ args: [Argument], _ scope: Scope, _ me: Value?) -> Value {
    func arguments() -> CallArguments { evaluate(args, scope, me) }
    switch f {
    case .ident("super"):
      if case let .instance(i)? = me, let parent = ancestors(i).first(where: { $0.functions.contains { $0.name == "constructor" } }),
         let c = parent.functions.first(where: { $0.name == "constructor" }) { _ = invoke(c, arguments(), i.scope, me) }
      return .undefined
    case let .ident(n):
      // The message of an assertion is only built when it fails.
      let operands = !n.hasPrefix("XCT") ? args.count : n.hasSuffix("Equal") ? 2 : n.hasPrefix("XCTAssert") || n == "XCTUnwrap" ? 1 : n == "XCTFail" ? 0 : args.count
      let a = evaluate(Array(args.prefix(operands)), scope, me)
      var found = scope.find(n)
      if found == nil, let me, language == .swift { found = own(me, n, a) }
      switch found ?? userType(n) ?? globals.find(n) {
      case let .function(d, s, m)?: return invoke(d, a, s, m)
      case let .type(d, s)?: return create(d, s, a)
      case nil:
        if let v = host.call(nil, n, a, self) ?? host.global(n).flatMap({ host.call($0, "()", a, self) }) { return v }
        if language == .swift, let me { switch me { case .instance, .type, .enumCase: break; default: if let v = builtin(me, n, a) ?? host.call(me, n, a, self) { return v } } }
        return .unknown("\(n)(…)")
      case let v?: return host.call(v, "()", a, self) ?? .unknown("\(n)(…)")
      }
    case let .member(x, n):
      if case .ident("super") = x {
        if case let .function(d, s, m)? = superMember(n, me) { return invoke(d, arguments(), s, m) }
        return .unknown("super.\(n)(…)")
      }
      let target = eval(x, scope, me), a = arguments()
      switch own(target, n, a) {
      case let .function(d, s, m)?: return invoke(d, a, s, m)
      case let .type(d, s)?: return create(d, s, a)
      default: break
      }
      if case let .object(o) = target, case let .function(d, s, m)? = o[n] { return invoke(d, a, s, m) }
      if case let .type(d, s) = target, n == "init" { return create(d, s, a) }
      if case let .array(l) = target, n == "append" || n == "push", let item = a[0] {
        var all = l + [item]
        if a.list[0].label == "contentsOf" { guard case let .array(more) = item else { return .unknown("a list built at run time") }; all = l + more }
        _ = store(.array(all), x, scope, me)
        return .undefined
      }
      if let v = builtin(target, n, a) { return v }
      if let v = host.call(target, n, a, self) { return v }
      if case .undefined = target { return .undefined }
      return .unknown("\(describe(target)).\(n)(…)")
    default:
      let v = eval(f, scope, me)
      if case let .function(d, s, m) = v { return invoke(d, arguments(), s, m) }
      return host.call(v, "()", arguments(), self) ?? .unknown("\(describe(v))(…)")
    }
  }

  private func create(_ d: TypeDecl, _ scope: Scope, _ args: CallArguments) -> Value {
    let i = Instance(merged(d), scope), me = Value.instance(i)
    if i.type.kind == "enum", args["rawValue"] != nil { return .unknown("\(d.name)(rawValue:)") }
    let name = language == .js ? "constructor" : "init"
    for x in lineage(i.type, scope) {
      if let f = best(x.functions.filter { $0.name == name }, args) { _ = invoke(f, args, scope, me); return me }
      if language == .swift, x.kind == "struct" || x.kind == "extension" { break }
    }
    for a in args.list { if let l = a.label { i.fields[l] = a.value } }
    return me
  }

  /// Gives `.intro` the enum it belongs to, once a declared type says which.
  private func typed(_ v: Value, _ type: String?) -> Value {
    guard case let .enumCase(n, nil, _) = v, let type else { return v }
    let d = types[type] ?? types[type.components(separatedBy: ".").last!] ?? types.first { $0.key.hasSuffix("." + type) }?.value
    guard let d else { return v }
    if d.cases.contains(where: { $0.name == n }) { return .enumCase(n, d, globals) }
    return own(.type(d, globals), n) ?? v
  }

  @discardableResult
  func invoke(_ f: FunctionDecl, _ args: CallArguments, _ scope: Scope, _ me: Value?) -> Value {
    depth += 1
    defer { depth -= 1 }
    guard depth < 40 else { return .unknown("calls nested too deeply in \(f.name)") }
    let caller: String? = { switch me { case let .instance(i)?: return i.type.name; case let .type(d, _)?: return d.name; default: return nil } }()
    if let caller { callers.append(caller) }
    defer { if caller != nil { callers.removeLast() } }
    let s = Scope(scope)
    if f.usesShorthand { for (k, a) in args.list.enumerated() { s.values["$\(k)"] = a.value } }
    var rest = args.list
    for (k, p) in f.params.enumerated() {
      var v: Value?
      if language == .js || f.name.isEmpty { v = k < args.count ? args[k] : nil }
      else if let at = rest.firstIndex(where: { $0.label == p.label }), p.label != nil || at == 0 { v = rest.remove(at: at).value }
      else if let first = rest.first, first.label == nil, p.fallback == nil || isFunction(first.value) { v = first.value; rest.removeFirst() }     // trailing closure
      if case .undefined? = v, p.fallback != nil, language == .js { v = nil }
      let bound = v ?? p.fallback.map { eval($0, s, me) } ?? .undefined
      if let keys = p.keys { for key in keys { if case let .object(o) = bound { s.values[key] = o[key] ?? .undefined } else { s.values[key] = .unknown(key) } } }
      else { s.values[p.name] = typed(bound, p.type) }
    }
    if !f.name.isEmpty { running.append(f) }
    defer { if !f.name.isEmpty { running.removeLast() } }
    declare(f.body, s)
    // Swift: a single expression is the result.
    if language == .swift, f.body.count == 1, case let .expr(e) = f.body[0].kind { return eval(e, s, me) }
    if case let .ret(v) = run(f.body, s, me) { return v }
    return .undefined
  }
  private func isFunction(_ v: Value) -> Bool { if case .function = v { return true }; return false }

  private func apply(_ f: Value?, _ args: [Value]) -> Value {
    guard case let .function(d, s, m)? = f else { return .unknown("a function") }
    return invoke(d, CallArguments(args.map { (nil, $0) }), s, m)
  }

  func callFunction(_ f: Value?, _ args: [Value] = []) -> Value { apply(f, args) }

  private func builtin(_ v: Value, _ n: String, _ a: CallArguments) -> Value? {
    switch v {
    case let .array(l):
      switch n {
      case "map": return .array(l.map { apply(a[0], [$0]) })
      case "forEach": l.forEach { _ = apply(a[0], [$0]) }; return .undefined
      case "filter":
        var out: [Value] = []
        for x in l { guard let t = apply(a[0], [x]).truth else { return .unknown("a filtered list") }; if t { out.append(x) } }
        return .array(out)
      case "firstIndex", "indexOf":
        guard let x = a[0] else { return nil }
        for (k, y) in l.enumerated() { if case .bool(true) = equal(x, y) { return .number(Double(k)) } }
        return n == "indexOf" ? .number(-1) : .undefined
      case "joined", "join": return l.allSatisfy { $0.text != nil } ? .string(l.compactMap(\.text).joined(separator: a[0]?.text ?? (n == "join" ? "," : ""))) : nil
      case "contains", "includes":
        guard let x = a[0] else { return nil }
        for y in l { if case .bool(true) = equal(x, y) { return .bool(true) } }
        return .bool(false)
      default: return nil
      }
    case let .string(s):
      switch n {
      case "toUpperCase", "uppercased": return .string(s.uppercased())
      case "toLowerCase", "lowercased": return .string(s.lowercased())
      case "trim": return .string(s.trimmingCharacters(in: .whitespacesAndNewlines))
      case "toString": return v
      case "includes", "contains": return a[0]?.text.map { .bool(s.contains($0)) }
      case "hasPrefix", "startsWith": return a[0]?.text.map { .bool(s.hasPrefix($0)) }
      case "concat": return a[0]?.text.map { .string(s + $0) }
      case "replace":
        guard let to = a[1]?.text else { return nil }
        if let from = a[0]?.text { return s.range(of: from).map { .string(s.replacingCharacters(in: $0, with: to)) } ?? v }
        if case let .unknown(re)? = a[0], re.hasPrefix("/"), let end = re.lastIndex(of: "/") {
          let pattern = String(re[re.index(after: re.startIndex)..<end]).replacingOccurrences(of: "{", with: "\\{").replacingOccurrences(of: "}", with: "\\}").replacingOccurrences(of: "\\\\", with: "\\")
          let safe = NSRegularExpression.escapedTemplate(for: to)
          guard let r = try? NSRegularExpression(pattern: pattern) else { return nil }
          let all = re[end...].contains("g"), ns = s as NSString
          let range = all ? NSRange(location: 0, length: ns.length) : (r.firstMatch(in: s, range: NSRange(location: 0, length: ns.length))?.range ?? NSRange(location: 0, length: 0))
          return .string(r.stringByReplacingMatches(in: s, range: range, withTemplate: safe))
        }
        return nil
      default: return nil
      }
    case .function where n == "call" || n == "bind": return nil
    default: return nil
    }
  }
}

/// Visible labels of React Native test ids, read from the app's source. On iOS a button's testID often does not reach
/// the accessibility tree while its text does, so a step is better off with the text.
struct AppLabels {
  private(set) var labels: [String: String] = [:]
  private var prefixes: [String] = []
  private var texts = Set<String>()
  private var byTestID: [String: String] = [:]

  init(directory: URL) throws {
    for f in try ImportFiles.list(directory, extensions: ["tsx", "jsx", "ts", "js"]) {
      if let t = try? String(contentsOf: f, encoding: .utf8) { read(t) }
    }
  }
  init(text: String) { read(text) }

  private mutating func read(_ source: String) {
    func matches(_ pattern: String, _ s: String) -> [[String]] {
      guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return [] }
      let ns = s as NSString
      return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) } }
    }
    for m in matches("(?:testID=\\{|testProperties\\()\\s*`([A-Za-z0-9_.-]+)\\$\\{[^}`]*\\}`", source) where !prefixes.contains(m[1]) { prefixes.append(m[1]) }
    // Opening tags: `<Name … >`, with braces and quotes skipped.
    let c = Array(source)
    var i = 0
    while i + 1 < c.count {
      guard c[i] == "<", c[i + 1].isUppercase else { i += 1; continue }
      var j = i + 1, depth = 0, quote: Character?
      while j < c.count {
        if let q = quote { if c[j] == q { quote = nil } }
        else if "\"'`".contains(c[j]) { quote = c[j] }
        else if c[j] == "{" { depth += 1 } else if c[j] == "}" { depth -= 1 }
        else if c[j] == ">", depth <= 0 { break }
        j += 1
      }
      let tag = String(c[i..<min(j + 1, c.count)])
      let text = matches("\\s(?:text|title|label)=(?:\\{\\s*)?[\"']([^\"'{}]+)[\"']", tag).first?[1]
      // `text={isLogin ? 'LOGIN' : 'SIGN UP'}`: either may be shown
      if text == nil, let computed = matches("\\s(?:text|title|label)=\\{([^{}]*)\\}", tag).first?[1] { for m in matches("'([^']+)'|\"([^\"]+)\"", computed) { texts.insert(m[1] + m[2]) } }
      let id = matches("testID=(?:\\{\\s*)?[\"']([^\"'{}]+)[\"']", tag).first?[1] ?? matches("testProperties\\(\\s*[\"']([^\"']+)[\"']", tag).first?[1]
      if let text { if let id { byTestID[id] = text } else { texts.insert(text) } }
      else if let id, j < c.count, c[j - 1] != "/" {
        // <Touchable testID="x"> <Text>Label</Text>
        let after = String(c[min(j + 1, c.count)..<min(j + 400, c.count)])
        if let m = matches("^\\s*<Text(?:[^<>{}]|\\{[^<>{}]*\\})*>\\s*([^<>{}]+?)\\s*</Text>", after).first { byTestID[id] = m[1] }
      }
      i += 1
    }
  }

  /// The text shown by the element with this id, when the source says so.
  func label(for id: String) -> String? {
    if let l = byTestID[id] { return l }
    for p in prefixes where id.hasPrefix(p) {
      let rest = String(id.dropFirst(p.count))
      if let l = byTestID[rest] { return l }
      if texts.contains(rest) { return rest }
    }
    return nil
  }
}
