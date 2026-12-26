// XCUITest (Swift) -> draft playbooks. One playbook per test class, one scenario per `test…` method, `setUp` as
// Background. Helpers, page objects and robots are followed when their source is under the imported folder (or --sources).
import Foundation
import UnderstudyCore

public enum XCUITestImporter {
  public static func importSuite(at url: URL, target: ImportTarget, sources: [URL] = []) throws -> SuiteImport {
    let root = ImportFiles.root(of: url)
    let wanted = try ImportFiles.list(url, extensions: ["swift"])
    var all = wanted
    // A single file still needs its helpers: they are looked for beside it.
    if wanted.count == 1 { all = try ImportFiles.list(root, extensions: ["swift"]) }
    for s in sources { all += try ImportFiles.list(s, extensions: ["swift"]) }
    var out = SuiteImport(format: "xcuitest")
    var program: [(URL, [Statement])] = []
    var seen = Set<String>()
    for f in all where seen.insert(f.path).inserted {
      guard let text = try? String(contentsOf: f, encoding: .utf8) else { out.failedFiles.append("\(CucumberImporter.relative(f, to: root)): cannot read it"); continue }
      program.append((f, CodeParser.parse(text, .swift)))
    }
    let wantedPaths = Set(wanted.map(\.path))
    var catalogue: [String: TypeDecl] = [:]
    for (_, statements) in program { for case let .type(d) in statements.map(\.kind) { merge(d, prefix: "", into: &catalogue) } }
    func isTestCase(_ name: String, _ depth: Int = 0) -> Bool {
      if name == "XCTestCase" { return true }
      return depth < 8 && (catalogue[name]?.inherits.contains { isTestCase($0, depth + 1) } ?? false)
    }
    for (file, statements) in program where wantedPaths.contains(file.path) {
      let relative = CucumberImporter.relative(file, to: root)
      var found = false
      var classes: [String] = []
      for case let .type(d) in statements.map(\.kind) where isTestCase(d.name) && !classes.contains(d.name) {
        guard let whole = catalogue[d.name], whole.functions.contains(where: isTest), d.functions.contains(where: isTest) else { continue }
        classes.append(d.name)
      }
      for c in classes {
        found = true
        let name = ImportFiles.name(file, under: root) + (classes.count > 1 ? "-" + c : "")
        let meta = PlaybookMeta(id: ImportFiles.id(name), title: words(c), app: target.app, platforms: target.platforms)
        let b = DraftBuilder(meta: meta, featureName: words(c))
        draft(c, catalogue, program.map(\.1), b, file: relative)
        out.playbooks.append(b.finish(name: name, source: CucumberImporter.relative(file, to: CucumberImporter.projectRoot(of: file))))
      }
      if statements.isEmpty { out.failedFiles.append("\(relative): nothing could be parsed") } else if found { out.parsedFiles += 1 } else { out.helperFiles.append(relative) }
    }
    if out.playbooks.isEmpty, out.failedFiles.isEmpty { throw UnderstudyError("import", "no XCTestCase with test methods in \(url.lastPathComponent)") }
    if target.app.isEmpty { out.warnings.append("no app id: add --ios, or fill in `app` in each draft") }
    return out
  }

  static func isTest(_ f: FunctionDecl) -> Bool { f.name.hasPrefix("test") && f.params.isEmpty && !f.isGetter && !f.isStatic }

  /// `testLoginShowsHome` -> "Login shows home"
  static func words(_ s: String) -> String {
    var t = s.hasPrefix("test") && s.count > 4 ? String(s.dropFirst(4)) : s
    t = t.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
      .replacingOccurrences(of: "([A-Z]+)([A-Z][a-z])", with: "$1 $2", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    let list = t.split(separator: " ").enumerated().map { k, w in k == 0 || w.count > 1 && w == w.uppercased()[...] ? String(w) : w.lowercased() }
    return list.joined(separator: " ")
  }

  private static func merge(_ d: TypeDecl, prefix: String, into types: inout [String: TypeDecl]) {
    let name = prefix + d.name
    if let known = types[name] {
      let into = TypeDecl(name: name, kind: known.kind == "extension" ? d.kind : known.kind)
      into.inherits = known.inherits + d.inherits
      into.functions = known.functions + d.functions
      into.properties = known.properties + d.properties
      into.cases = known.cases + d.cases
      into.types = known.types + d.types
      types[name] = into
    } else {
      let copy = TypeDecl(name: name, kind: d.kind)
      copy.inherits = d.inherits; copy.functions = d.functions; copy.properties = d.properties; copy.cases = d.cases; copy.types = d.types
      types[name] = copy
    }
    for inner in d.types { merge(inner, prefix: name + ".", into: &types) }
  }

  private static func draft(_ name: String, _ types: [String: TypeDecl], _ program: [[Statement]], _ b: DraftBuilder, file: String) {
    guard let d = types[name] else { return }
    func interpreter(_ host: XCUIHost) -> Interpreter {
      let i = Interpreter(.swift, b, host)
      i.types = types
      for s in program.joined() {
        switch s.kind {
        case let .function(f): i.globals.values[f.name] = .function(f, i.globals, me: nil)
        case let .declare(names, _, e?, _) where names.count == 1: i.globals.values[names[0]] = i.eval(e, i.globals, nil)
        default: break
        }
      }
      return i
    }
    let hooks = ["setUp", "setUpWithError"]
    func lineage(_ n: String) -> [TypeDecl] { types[n].map { [$0] + $0.inherits.flatMap(lineage) } ?? [] }
    let chain = lineage(name)
    func method(_ n: String) -> FunctionDecl? { chain.lazy.compactMap { $0.functions.last { $0.name == n && !$0.isStatic } }.first }

    for (k, test) in d.functions.filter(isTest).enumerated() {
      let host = XCUIHost(), i = interpreter(host)
      let me = Value.instance(Instance(d, i.globals))
      var setUp = DraftBuilder.Scenario(name: "Background")
      for h in hooks {
        // The inherited set-up is followed through `super.setUp()`; without that call it does not run.
        if let f = method(h) { i.record(f.body, of: f, in: Scope(i.globals), me: me, file: file, into: &setUp) }
      }
      if k == 0 { b.background = setUp }
      var s = DraftBuilder.Scenario(name: words(test.name))
      i.declare(test.body, Scope(i.globals))
      if test.body.isEmpty { s.entries.append(.init(source: test.name, location: file, pieces: [.todo("the test has no body the importer can read", check: true)])) }
      i.record(test.body, of: test, in: Scope(i.globals), me: me, file: file, into: &s)
      i.settleAlerts(&s)
      b.scenarios.append(s)
    }
    for h in ["tearDown", "tearDownWithError"] {
      guard let f = method(h) else { continue }
      let host = XCUIHost(), i = interpreter(host)
      var scratch = DraftBuilder.Scenario(name: "Teardown")
      i.record(f.body, of: f, in: Scope(i.globals), me: .instance(Instance(d, i.globals)), file: file, into: &scratch)
      for e in scratch.entries {
        let ui = DraftBuilder.status(e.pieces) != .runtime && e.source.range(of: "\\.terminate\\(\\)", options: .regularExpression) == nil
        b.teardown.entries.append(.init(source: e.source, location: e.location, pieces: ui ? [.todo("clean-up after a test has no playbook form", check: false)] : [.runtime("the app is restarted by the next scenario")]))
      }
    }
  }
}

final class XCUIHost: Host {
  private var configured: [String] = []          // launch arguments and environment set so far

  private static let roles: [String: String?] = [
    "buttons": "button", "staticTexts": "text", "textFields": "field", "secureTextFields": "field", "searchFields": "field", "textViews": "field",
    "otherElements": nil, "cells": nil, "images": nil, "links": nil, "switches": "switch", "toggles": "switch", "navigationBars": "screen-title", "tables": nil,
    "collectionViews": nil, "scrollViews": nil, "segmentedControls": nil, "menuItems": nil, "icons": nil, "tabs": "tab", "checkBoxes": nil, "pickers": nil,
    "pickerWheels": "wheel", "sliders": "slider", "webViews": nil, "alerts": "alert", "sheets": "alert", "keyboards": "keyboard", "keys": "keyboard", "tabBars": "tabBar",
    "datePickers": nil, "maps": nil, "popovers": nil, "toolbars": nil, "menus": nil, "windows": nil, "steppers": nil, "activityIndicators": nil, "progressIndicators": nil,
    "dialogs": "alert", "comboBoxes": "field", "radioButtons": nil, "pageIndicators": nil, "statusBars": nil, "groups": nil, "disclosureTriangles": nil,
  ]

  func typeName(_ v: Value) -> String? {
    switch v {
    case .host("app", _): return "XCUIApplication"
    case .host("query", _): return "XCUIElementQuery"
    case .element: return "XCUIElement"
    case .host("ProcessInfo.processInfo", _): return "ProcessInfo"
    case .array: return "Array"
    case .string: return "String"
    default: return nil
    }
  }
  func fails(_ body: [Statement]) -> Bool {
    guard !body.isEmpty else { return false }
    return body.contains { $0.text.range(of: "^(return\\s+)?(XCTFail|fatalError|preconditionFailure)\\b|^throw\\b", options: .regularExpression) != nil }
  }

  func global(_ n: String) -> Value? {
    ["XCUIApplication", "XCUIDevice", "XCTWaiter", "XCTContext", "NSPredicate", "XCUIScreen", "ProcessInfo", "Thread", "XCTAttachment", "XCTExpectedFailure", "NSLocale"].contains(n) ? .host(n, []) : nil
  }

  // MARK: elements

  /// A query is (role, what narrowed it so far); `Elements` inside an alert or a tab bar keep that context as role.
  private func query(_ role: String?, rest: [String] = [], unusable: String? = nil) -> Value {
    .host("query", [role.map(Value.string) ?? .undefined, .array(rest.map(Value.string)), unusable.map(Value.string) ?? .undefined])
  }
  private func parts(_ v: [Value]) -> (String?, [String], String?) {
    var rest: [String] = []
    if case let .array(l) = v[1] { rest = l.compactMap(\.text) }
    return (v[0].text, rest, v[2].text)
  }

  private func child(_ n: String, of r: Value) -> Value? {
    guard let role = Self.roles[n] else { return nil }
    var inherited: String?
    switch r {
    case let .element(e):
      if e.role == "keyboard" || e.role == "tabBar" { inherited = e.role }
      if let u = e.unusable, e.role != "tabBar", e.role != "keyboard", e.role != "screen-title", !u.hasPrefix("the element has no name") { return query(role, unusable: u) }
    case let .host("query", v): let p = parts(v); if p.0 == "keyboard" || p.0 == "tabBar" { inherited = p.0 }
    default: break
    }
    if inherited == "tabBar", role == "button" { return query("tab") }
    if inherited == "keyboard" { return query("keyboard") }
    return query(role)
  }

  private func named(_ v: [Value], _ name: Value?, _ i: Interpreter) -> Value {
    let (role, rest, unusable) = parts(v)
    guard let t = name?.text else {
      let what = i.describe(name)
      return .element(UIElementRef(kind: .any, name: what, role: role, unusable: "an element whose name is built at run time: \(what)"))
    }
    var e = UIElementRef(kind: role == "alert" ? .text : .id, name: t, role: role, rest: rest, unusable: unusable)
    if role == "keyboard" { e.unusable = "a key of the on-screen keyboard: \(t)" }
    return .element(e)
  }
  private func unnamed(_ v: [Value]) -> Value {
    let (role, _, unusable) = parts(v)
    if role == "alert" { return .element(UIElementRef(kind: .alert, name: "alert", role: "alert")) }
    return .element(UIElementRef(kind: .any, name: role ?? "element", role: role, unusable: unusable ?? "the element has no name, only a type: \(role ?? "any")"))
  }

  func index(_ r: Value, _ a: CallArguments, _ i: Interpreter) -> Value? {
    switch r {
    case let .host("query", v): return named(v, a[0], i)
    case .host("launchEnvironment", _), .host("launchArguments", _): return .unknown("a launch setting")
    default: return nil
    }
  }

  func member(_ r: Value, _ n: String, _ i: Interpreter) -> Value? {
    switch r {
    case .host("app", _):
      if n == "launchArguments" || n == "launchEnvironment" { return .host(n, []) }
      if ["exists", "isHittable"].contains(n) { return .condition(.other("the app is running")) }
      if n == "state" { return .unknown("the state of the app") }
      return child(n, of: r)
    case let .host("query", v):
      if ["firstMatch", "element"].contains(n) { return unnamed(v) }
      if n == "count" { return .unknown("a count of elements") }
      return child(n, of: r)
    case let .element(e):
      switch n {
      case "firstMatch", "element": return r
      case "exists": return .condition(.exists(e, true))
      case "isHittable": return .condition(.exists(e, true))
      case "label", "value", "title", "placeholderValue": return n == "placeholderValue" ? .unknown("the placeholder of \(e.name)") : .textOf(e)
      case "isEnabled", "isSelected", "hasFocus": return .condition(.other("\(n) of \(e.name)"))
      case "identifier": return e.unusable == nil ? .string(e.name) : .unknown("an identifier")
      case "frame": return .unknown("the position of \(e.name)")
      default: return child(n, of: r)
      }
    case .host("ProcessInfo.processInfo", _): return n == "arguments" ? .array([]) : n == "environment" ? .object([:]) : .unknown("the process's \(n)")
    case .host("XCUIDevice", _): return .host(n == "shared" ? "XCUIDevice" : "device.\(n)", [])
    case let .host(s, _): return ["screen", "attachment"].contains(s) ? r : .host("\(s).\(n)", [])
    default: return nil
    }
  }

  func compare(_ a: Value, _ b: Value) -> Value? {
    switch (a, b) {
    case let (.host("waited", v), .enumCase(n, _, _)), let (.enumCase(n, _, _), .host("waited", v)):
      guard case let .condition(c) = v[0] else { return nil }
      return n == "completed" ? .condition(c) : n == "timedOut" ? .condition(c.negated) : nil
    default: return nil
    }
  }

  func assign(_ r: Value, _ n: String, _ v: Value, _ i: Interpreter) -> Bool {
    switch r {
    case .host("app", _) where n == "launchArguments" || n == "launchEnvironment":
      configured = []
      switch v {
      case let .array(l): configured = l.isEmpty ? [] : ["\(n): \(l.map { i.describe($0) }.joined(separator: " "))"]
      case let .object(o): configured = o.isEmpty ? [] : ["\(n): \(o.keys.sorted().joined(separator: ", "))"]
      default: configured = [n]
      }
      return true
    case .host("launchEnvironment", _): configured.append("launchEnvironment"); return true
    case .host("XCUIDevice", _) where n == "orientation":
      if case .enumCase("portrait", _, _) = v { i.emit(.runtime("the device is held upright")) } else { i.todo("turns the device: \(i.describe(v))") }
      return true
    case .host("attachment", _): return true
    case let .host(s, _) where s.hasPrefix("XCTExpectedFailure"): return true
    case .instance: return false
    default: return false
    }
  }

  // MARK: calls

  func call(_ r: Value?, _ n: String, _ a: CallArguments, _ i: Interpreter) -> Value? {
    guard let r else { return function(n, a, i) }
    switch r {
    case .host("XCUIApplication", _) where n == "()":
      if a.count > 0 { return .host("another app", []) }
      return .host("app", [])
    case .host("XCTAttachment", _) where n == "()": return .host("attachment", [])
    case .host("NSPredicate", _) where n == "()": return predicate(a, i)
    case .host("app", _): return app(n, a, i)
    case .host("XCTExpectedFailure", _), .host("XCTExpectedFailure.Options", _): return .host("XCTExpectedFailure.Options", [])
    case .host("NSLocale", _) where n == "characterDirection":
      return a[0]?.text.map { .enumCase(["ar", "he", "fa", "ur"].contains($0) ? "rightToLeft" : "leftToRight", nil, nil) }
    case .host("launchArguments", _) where n == "append" || n == "removeAll":
      if n == "removeAll" { configured = [] } else { configured.append("launchArguments") }
      return .undefined
    case let .host("query", v): return queryCall(v, n, a, i)
    case let .element(e): return element(e, n, a, i)
    case .host("XCTContext", _) where n == "runActivity": return i.callFunction(a.list.last?.value, [.unknown("an activity")])
    case .host("XCTWaiter", _) where n == "wait", .host("waiter", _) where n == "wait": return .host("waited", [.condition(waited(a["for"], i))])
    case .host("XCTWaiter", _) where n == "()": return .host("waiter", [])
    case .host("XCUIScreen.main", _), .host("XCUIScreen", _): return .host("screen", [])
    case .host("XCUIDevice", _) where n == "press": i.todo("presses a hardware button: \(i.describe(a[0]))"); return .undefined
    case .host("Thread", _) where n == "sleep": return function("sleep", a, i)
    case let .host("coordinate", v):
      guard case let .element(e) = v[0] else { return nil }
      if n == "tap" { var e = e; e.rest.append("taps at a point inside the element"); i.tap(e) } else if n == "withOffset" { return r } else { i.todo("a gesture from a point: \(n) on \(e.name)") }
      return .undefined
    case .instance:          // XCTestCase's own methods, called through a stored test case or self
      return function(n, a, i)
    default: return nil
    }
  }

  private func app(_ n: String, _ a: CallArguments, _ i: Interpreter) -> Value? {
    switch n {
    case "launch", "activate":
      i.emit(.step(.context, "the app is launched"))
      if n == "activate" { i.todo("brings the app to the front without restarting it") }
      if !configured.isEmpty { i.todo("launch settings cannot be passed: \(StepDefinitionScanner.unique(configured).joined(separator: "; "))") }
      return .undefined
    case "terminate": i.emit(.runtime("launching the app again ends it first")); return .undefined
    case "screenshot": i.emit(.runtime("every step keeps a screenshot")); return .host("screen", [])
    case "swipeUp", "swipeDown", "swipeLeft", "swipeRight": swipe(n, i); return .undefined
    case "descendants", "children": return query(nil, rest: [])
    case "open": i.todo("opens a link: \(i.describe(a[0]))"); return .undefined
    case "typeText": i.todo("types into whatever has the focus: name the field to enter \(i.describe(a[0]))"); return .undefined
    case "waitForExistence": return .condition(.other("the app is running"))
    case "tap": i.todo("taps the middle of the app"); return .undefined
    default: return nil
    }
  }
  private func swipe(_ n: String, _ i: Interpreter) { i.emit(.step(.action, "I swipe \(n.dropFirst(5).lowercased())")) }

  private func queryCall(_ v: [Value], _ n: String, _ a: CallArguments, _ i: Interpreter) -> Value? {
    let (role, rest, unusable) = parts(v)
    switch n {
    case "matching", "containing", "element":
      if let id = a["identifier"] {
        guard n != "containing" else { return query(role, unusable: "an element found by what it contains: \(i.describe(id))") }
        if case let .element(e) = named(v, id, i) { return .element(e) }
      }
      if let at = a["boundBy"] ?? a["at"] {
        if case let .number(k) = at, k == 0, case let .element(e) = unnamed(v) { return .element(e) }
        return .element(UIElementRef(kind: .any, name: role ?? "element", role: role, unusable: "picks an element by position: \(i.describe(at))"))
      }
      for p in a.list {
        if case let .host("predicate", x) = p.value { return .element(x[0].text.map { t in
          UIElementRef(kind: .text, name: t, role: role, rest: rest + (x[1].text.map { [$0] } ?? []), unusable: unusable) }
          ?? UIElementRef(kind: .any, name: role ?? "element", role: role, unusable: x[1].text ?? "a predicate")) }
      }
      return query(role, unusable: "an element found by type or predicate: \(i.describe(a[0]))")
    case "descendants", "children": return query(nil, rest: rest, unusable: unusable)
    default: return nil
    }
  }

  /// "label == %@", "identifier == 'x'", "label CONTAINS %@", "exists == true"
  private func predicate(_ a: CallArguments, _ i: Interpreter) -> Value {
    if case .function? = a[0] { return .host("predicate", [.undefined, .string("a predicate written as code"), a[0]!]) }
    guard let f = a["format"]?.text else { return .host("predicate", [.undefined, .string("a predicate written as code")]) }
    let values = a.list.dropFirst().map(\.value)
    let clauses = f.components(separatedBy: .whitespaces).filter { !$0.isEmpty }.joined(separator: " ")
    if clauses.range(of: "^(exists|hittable|isHittable|enabled|isEnabled|selected|isSelected) ?(==|=) ?(true|false|1|0|YES|NO)( (AND|&&) (exists|hittable|isHittable) ?== ?(true|1))?$", options: [.regularExpression, .caseInsensitive]) != nil {
      return .host("state", [.string(clauses)])
    }
    // `label == %@ OR identifier == %@` with one value is what a quoted name means here.
    let names = clauses.components(separatedBy: " OR ")
    let equality = "^(label|identifier|title) ?(==|=|LIKE) ?(%@|['\"][^'\"]*['\"])$"
    if names.allSatisfy({ $0.range(of: equality, options: .regularExpression) != nil }) {
      var found = Set<String>(), k = 0
      for c in names {
        if c.contains("%@") { if k < values.count, let t = values[k].text { found.insert(t) } else { found.insert("\u{0}") }; k += 1 }
        else if let m = c.range(of: "['\"][^'\"]*['\"]", options: .regularExpression) { found.insert(String(c[m].dropFirst().dropLast())) }
      }
      if found.count == 1, let t = found.first, t != "\u{0}" { return .host("predicate", [.string(t), .undefined]) }
    }
    if clauses.range(of: "^(label|identifier) (CONTAINS|BEGINSWITH|ENDSWITH)(\\[c?d?\\])? (%@|['\"][^'\"]*['\"])$", options: .regularExpression) != nil,
       let t = values.first?.text ?? clauses.range(of: "['\"][^'\"]*['\"]", options: .regularExpression).map({ String(clauses[$0].dropFirst().dropLast()) }) {
      return .host("predicate", [.string(t), .string("matches part of a name: \(clauses)")])
    }
    return .host("predicate", [.undefined, .string("a predicate: \(clauses)")])
  }

  private func state(_ p: Value?, of v: Value?, _ i: Interpreter) -> UICondition {
    if case let .host("state", s)? = p, let f = s[0].text?.lowercased(), case let .element(e)? = v {
      let wanted = f.range(of: "== ?(true|1|yes)", options: .regularExpression) != nil
      if f.contains("selected") || f.contains("enabled") { return .other("\(f) of \(e.name)") }
      return .exists(e, wanted)
    }
    if case let .host("predicate", x)? = p, x.count == 3 {
      if case let .condition(c) = i.callFunction(x[2], [.undefined, .undefined]) { return c }
      return .other("a predicate written as code")
    }
    return .other("a predicate on \(i.describe(v))")
  }
  private func waited(_ v: Value?, _ i: Interpreter) -> UICondition {
    var list: [UICondition] = []
    if case let .array(l)? = v { for x in l { if case let .host("expected", c) = x, case let .condition(u) = c[0] { list.append(u) } else { list.append(.other("an expectation: \(i.describe(x))")) } } }
    return list.count == 1 ? list[0] : list.isEmpty ? .other("expectations") : .all(list)
  }

  private func element(_ e: UIElementRef, _ n: String, _ a: CallArguments, _ i: Interpreter) -> Value? {
    switch n {
    case "tap", "click":
      if e.role == "tabBar" || e.role == "wheel" { i.todo("taps a \(e.role!) as a whole"); return .undefined }
      if a.count > 0 { i.todo("a tap with several fingers or times on \(e.name)"); return .undefined }
      i.tap(e); return .undefined
    case "typeText":
      if a[0]?.text == "\n" { i.todo("presses Return in \(e.name)"); return .undefined }
      if let t = a[0]?.text, t.hasSuffix("\n") { i.type(e, .string(String(t.dropLast())), replacing: false); i.todo("presses Return in \(e.name)"); return .undefined }
      i.type(e, a[0], replacing: false); return .undefined
    case "waitForExistence": return .condition(.exists(e, true))
    case "waitForNonExistence": return .condition(.exists(e, false))
    case "swipeUp", "swipeDown", "swipeLeft", "swipeRight":
      swipe(n, i)
      i.todo("the swipe starts on one element: \(e.name)")
      return .undefined
    case "doubleTap", "twoFingerTap", "press", "pinch", "rotate", "adjust", "pressForDuration", "scroll", "hover", "rightClick":
      i.todo("a gesture without playbook form: \(n) on \(e.name)"); return .undefined
    case "coordinate": return .host("coordinate", [.element(e)])
    case "children", "descendants", "matching", "containing": return query(nil, unusable: e.unusable)
    case "screenshot": i.emit(.runtime("every step keeps a screenshot")); return .host("screen", [])
    case "element": return .element(WDIOHost.picked(e, { if case let .number(k)? = a["boundBy"] { return Int(k) }; return 0 }()))
    default: return nil
    }
  }

  private func function(_ n: String, _ a: CallArguments, _ i: Interpreter) -> Value? {
    switch n {
    case "XCTAssert", "XCTAssertTrue": i.assert(a[0] ?? .undefined); return .undefined
    case "XCTAssertFalse": i.assert(a[0] ?? .undefined, false); return .undefined
    case "XCTAssertEqual", "XCTAssertNotEqual":
      let v = i.equal(a[0] ?? .undefined, a[1] ?? .undefined)
      if case .unknown = v { i.todo("compares values the importer cannot follow: \(i.describe(a[0])) and \(i.describe(a[1]))", check: true) } else { i.assert(v, n == "XCTAssertEqual") }
      return .undefined
    case "XCTAssertNotNil", "XCTAssertNil":
      i.todo("a check on a value, not on the screen: \(i.describe(a[0]))", check: true); return .undefined
    case "XCTUnwrap": return a[0]
    case "XCTFail": i.todo("a check that always fails here", check: true); return .undefined
    case "sleep", "usleep":
      guard case let .number(s)? = a[0] else { return nil }
      i.emit(.step(.action, "I wait \((.number(n == "usleep" ? s / 1_000_000 : s) as Value).text ?? "1") second\(s == 1 ? "" : "s")"))
      return .undefined
    case "expectation":
      if let p = a["for"] { return .host("expected", [.condition(state(p, of: a["evaluatedWith"], i))]) }
      return nil
    case "XCTNSPredicateExpectation": return .host("expected", [.condition(state(a["predicate"], of: a["object"], i))])
    case "waitForExpectations": i.todo("waits for an expectation", check: true); return .undefined
    case "wait", "fulfillment":
      if let f = a["for"] ?? a["of"] { i.assert(.condition(waited(f, i))); return .undefined }
      return nil
    case "XCTExpectFailure": return a.list.last.map { i.callFunction($0.value) }
    case "add": if case .host("attachment", _)? = a[0] { i.emit(.runtime("every step keeps a screenshot")); return .undefined }; return nil
    case "print", "debugPrint", "NSLog": i.emit(.runtime("a log line")); return .undefined
    case "addUIInterruptionMonitor": i.todo("handles an unexpected system alert: use an interruption policy"); return .undefined
    case "removeUIInterruptionMonitor": return .undefined
    case "String": return a["describing"].map { .unknown(i.describe($0)) } ?? a[0].flatMap { $0.text.map(Value.string) }
    case "Set", "Array": return a[0]
    case "XCTSkip", "XCTSkipIf", "XCTSkipUnless": i.todo("may skip the test: \(i.describe(a[1] ?? a[0]))"); return .undefined
    case "precondition", "assert": return .undefined
    default: return nil
    }
  }
}
