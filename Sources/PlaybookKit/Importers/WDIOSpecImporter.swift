// WebdriverIO / Appium specs (mocha, TypeScript or JavaScript) -> draft playbooks. One playbook per spec file, one
// scenario per `it`, `beforeEach` as Background. Page and screen objects are followed through their imports.
import Foundation
import UnderstudyCore

public enum WDIOSpecImporter {
  /// `labels`: the app's source folder, to replace test ids of buttons by the text they show.
  public static func importSuite(at url: URL, target: ImportTarget, appSource: URL? = nil) throws -> SuiteImport {
    let root = ImportFiles.root(of: url)
    let all = try ImportFiles.list(url, extensions: StepDefinitionScanner.extensions)
    let labels = try appSource.map(AppLabels.init(directory:))
    var out = SuiteImport(format: "wdio")
    for file in all {
      let name = CucumberImporter.relative(file, to: root)
      guard let text = try? String(contentsOf: file, encoding: .utf8) else { out.failedFiles.append("\(name): cannot read it"); continue }
      guard text.range(of: "(?<![\\w$.])(describe|it|test)(\\.\\w+)?\\s*\\(", options: .regularExpression) != nil else { out.helperFiles.append(name); continue }
      out.parsedFiles += 1
      let host = WDIOHost(platform: target.platform)
      let playbookName = ImportFiles.name(file, under: root, droppingSuffixes: [".spec", ".e2e", ".test"])
      let meta = PlaybookMeta(id: ImportFiles.id(playbookName), app: target.app, platforms: target.platforms)
      let b = DraftBuilder(meta: meta, featureName: playbookName)
      let modules = JSModules(host: host, builder: b, labels: labels)
      modules.load(file)
      // Code outside the tests that could not be followed may have defined tests of its own.
      for case let .todo(why, _) in modules.interpreter.pieces { out.warnings.append("\(name): outside the tests: \(why)") }
      let suite = host.root
      if suite.tests.isEmpty, suite.groups.isEmpty { out.failedFiles.append("\(name): no test found"); out.parsedFiles -= 1; continue }
      let title = suite.groups.count == 1 && suite.tests.isEmpty ? suite.groups[0].name.trimmingCharacters(in: CharacterSet(charactersIn: ", ")) : playbookName
      b.featureName = title
      b.meta.title = title
      draft(suite, modules, b, file: name)
      if host.branched, target.app.count > 1 {
        out.warnings.append("\(name): the code differs by platform; the \(target.platform.rawValue) branch was followed. Check the steps on the other platform.")
      }
      out.playbooks.append(b.finish(name: playbookName, source: CucumberImporter.relative(file, to: CucumberImporter.projectRoot(of: file))))
    }
    if out.playbooks.isEmpty, out.failedFiles.isEmpty { throw UnderstudyError("import", "no spec with `it(…)` in \(url.lastPathComponent)") }
    if target.app.isEmpty { out.warnings.append("no app id: add --ios or --android, or fill in `app` in each draft") }
    return out
  }

  private static func draft(_ suite: TestGroup, _ modules: JSModules, _ b: DraftBuilder, file: String) {
    // Hooks that apply to every test become the Background; hooks of inner groups are repeated in their scenarios.
    var shared = suite
    var common = suite.before
    while shared.tests.isEmpty, shared.groups.count == 1 { shared = shared.groups[0]; common += shared.before }
    b.background.entries.append(.init(source: "(session start)", location: file, pieces: [.step(.context, "the app is launched")]))
    func run(_ hooks: [Hook], into s: inout DraftBuilder.Scenario) {
      for h in hooks {
        modules.record(h.body, file: file, into: &s)
        if h.once { s.entries.append(.init(source: "before(…)", location: file, pieces: [.todo("runs once before all tests; here it runs before each", check: false)])) }
      }
    }
    run(common, into: &b.background)
    func visit(_ g: TestGroup, _ inherited: [Hook], _ path: String) {
      for t in g.tests {
        var s = DraftBuilder.Scenario(name: path + t.name)
        if let body = t.body {
          modules.newTest()
          run(inherited, into: &s)
          modules.record(body, file: file, into: &s)
          modules.interpreter.settleAlerts(&s)
        } else {
          s.entries.append(.init(source: "it.skip('\(t.name)')", location: file, pieces: [.todo("skipped in the source", check: true)]))
        }
        b.scenarios.append(s)
      }
      for x in g.groups { visit(x, inherited + x.before, path + x.name.trimmingCharacters(in: CharacterSet(charactersIn: ", ")) + ": ") }
    }
    visit(shared, [], "")
    func after(_ g: TestGroup) -> [Hook] { g.after + g.groups.flatMap(after) }
    for h in after(suite) {
      var scratch = DraftBuilder.Scenario(name: "Teardown")
      modules.record(h.body, file: file, into: &scratch)
      for e in scratch.entries {
        let ui = DraftBuilder.status(e.pieces) != .runtime
        b.teardown.entries.append(.init(source: e.source, location: e.location, pieces: ui ? [.todo("clean-up after a test has no playbook form", check: false)] : e.pieces))
      }
    }
  }
}

struct Hook { var body: Value; var once: Bool }
final class TestGroup {
  var name: String
  var tests: [(name: String, body: Value?)] = []
  var groups: [TestGroup] = []
  var before: [Hook] = [], after: [Hook] = []
  init(_ n: String) { name = n }
}

/// Loads modules on demand and binds their imports.
final class JSModules {
  let interpreter: Interpreter
  private let host: WDIOHost
  private var scopes: [String: Scope] = [:]

  init(host: WDIOHost, builder: DraftBuilder, labels: AppLabels?) {
    self.host = host
    interpreter = Interpreter(.js, builder, host, labels: labels)
  }

  @discardableResult func load(_ file: URL) -> Scope {
    if let s = scopes[file.path] { return s }
    let scope = Scope(interpreter.globals)
    scopes[file.path] = scope
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return scope }
    let statements = CodeParser.parse(text, .js)
    let imports = StepDefinitionScanner.imports(JSSource(text), file: file)
    for case let .declare(names, _, _, type?) in statements.map(\.kind) where type == "import" {
      for n in names.map({ $0.split(separator: " ").map(String.init) }) where n.count == 2 {
        guard let target = imports[n[1]], target.path != file.path else { continue }
        let other = load(target)
        scope.values[n[1]] = n[0] == "*" ? .object(other.values) : other.values[n[0]] ?? .unknown(n[1])
      }
    }
    interpreter.declare(statements, scope)
    for s in statements {
      switch s.kind {
      case .type, .function, .unparsed: continue
      default: _ = interpreter.run([s], scope, nil)
      }
    }
    return scope
  }

  func newTest() { host.alertOpen = false }

  func record(_ f: Value, file: String, into s: inout DraftBuilder.Scenario) {
    guard case let .function(d, scope, me) = f else {
      s.entries.append(.init(source: interpreter.describe(f), location: file, pieces: [.todo("the test body is not written in place", check: true)]))
      return
    }
    let inner = Scope(scope)
    interpreter.declare(d.body, inner)
    interpreter.record(d.body, in: inner, me: me, file: file, into: &s)
  }
}

final class WDIOHost: Host {
  let platform: Platform
  var root = TestGroup("")
  var branched = false
  var alertOpen = false
  private var stack: [TestGroup] = []

  init(platform: Platform) { self.platform = platform; stack = [root] }

  // MARK: selectors

  static func element(_ selector: String) -> UIElementRef {
    func quotedValue(_ s: String) -> String? {
      s.range(of: "(?<=[\"'])[^\"']*(?=[\"'])", options: .regularExpression).map { String(s[$0]) }
    }
    let s = selector
    if s.hasPrefix("~") { return UIElementRef(kind: .id, name: String(s.dropFirst())) }
    if s.hasPrefix("id:") || s.hasPrefix("id=") { return UIElementRef(kind: .id, name: String(s.dropFirst(3))) }
    if s.hasPrefix("-ios predicate string:") || s.hasPrefix("-ios class chain:") {
      if s.range(of: "type\\s*==\\s*'XCUIElementTypeAlert'\\s*$", options: .regularExpression) != nil { return UIElementRef(kind: .alert, name: "alert") }
      let body = String(s[s.index(after: s.firstIndex(of: ":")!)...])
      if s.hasPrefix("-ios predicate"), body.range(of: "\\b(AND|OR|NOT)\\b", options: .regularExpression) == nil,
         let m = body.range(of: "^\\s*(name|label)\\s*==\\s*[\"'][^\"']*[\"']\\s*$", options: .regularExpression), let v = quotedValue(String(body[m])) {
        return UIElementRef(kind: body.contains("label") ? .text : .id, name: v)
      }
      return UIElementRef(kind: .any, name: s, unusable: "an iOS predicate or class chain: \(s)")
    }
    if s.hasPrefix("android=") {
      if let m = s.range(of: "^android=new UiSelector\\(\\)\\.(text|description|resourceId)\\(\"[^\"]*\"\\)$", options: .regularExpression), let v = quotedValue(String(s[m])) {
        return UIElementRef(kind: s.contains(".text(") ? .text : .id, name: v)
      }
      return UIElementRef(kind: .any, name: s, unusable: "a UiAutomator selector: \(s)")
    }
    if s.contains("//") {
      if s.range(of: "@resource-id=\"[^\"]*(alert_title|android:id/message)\"", options: .regularExpression) != nil { return UIElementRef(kind: .alert, name: "alert") }
      if let m = s.range(of: "\\[@(text|label|name|content-desc)=[\"'][^\"']*[\"']\\]$", options: .regularExpression), !s[..<m.lowerBound].contains("["), let v = quotedValue(String(s[m])) {
        return UIElementRef(kind: s[m].contains("@text") || s[m].contains("@label") ? .text : .id, name: v)
      }
      return UIElementRef(kind: .any, name: s, unusable: "an XPath selector: \(s)")
    }
    if s.hasPrefix("=") { return UIElementRef(kind: .text, name: String(s.dropFirst().drop { $0 == "=" })) }
    return UIElementRef(kind: .any, name: s, unusable: "a web (CSS) selector: \(s)")
  }

  // MARK: Host

  func typeName(_ v: Value) -> String? { nil }
  func fails(_ body: [Statement]) -> Bool { body.contains { $0.text.hasPrefix("throw ") } }

  func global(_ n: String) -> Value? {
    switch n {
    case "driver", "browser": return .host("driver", [])
    case "expect", "expectWebdriverIO", "console", "$", "$$", "describe", "context", "suite", "it", "test", "xit", "xdescribe", "xtest", "process": return .host(n, [])
    default: return nil
    }
  }

  func member(_ r: Value, _ n: String, _ i: Interpreter) -> Value? {
    switch r {
    case .host("driver", _):
      switch n {
      case "isIOS": branched = true; return .bool(platform == .ios)
      case "isAndroid": branched = true; return .bool(platform == .android)
      case "isMobile": return .bool(true)
      default: return .host("driver.\(n)", [])
      }
    case .host("describe", _), .host("it", _), .host("test", _), .host("context", _), .host("suite", _):
      guard case let .host(base, _) = r else { return nil }
      return ["skip", "only"].contains(n) ? .host(n == "skip" ? "x" + (base == "test" || base == "it" ? "it" : "describe") : base, []) : nil
    case let .host("expectation", v) where n == "not": return .host("expectation", [v[0], .bool(!(v[1].truth ?? true))])
    case let .host("expect", v) where n == "not": return .host("expect.not", v)
    default: return nil
    }
  }

  func index(_ r: Value, _ args: CallArguments, _ i: Interpreter) -> Value? {
    if case let .host("elements", v) = r, case let .element(e) = v[0], case let .number(n)? = args[0] { return .element(Self.picked(e, Int(n))) }
    return nil
  }
  static func picked(_ e: UIElementRef, _ n: Int) -> UIElementRef {
    var e = e
    if n > 0 { e.unusable = e.unusable ?? "picks an element by position: \(n + 1) of \(e.name)" } else { e.rest.append("picks the first of several elements: \(e.name)") }
    return e
  }

  func assign(_ r: Value, _ n: String, _ v: Value, _ i: Interpreter) -> Bool { false }

  func compare(_ a: Value, _ b: Value) -> Value? {
    // `(await el.getAttribute('checked')) === 'true'`
    nil
  }

  func call(_ r: Value?, _ n: String, _ a: CallArguments, _ i: Interpreter) -> Value? {
    guard let r else {
      switch n {
      case "$": return select(nil, a, i)
      case "$$": return select(nil, a, i).map { .host("elements", [$0]) }
      case "expect", "expectWebdriverIO": return .host("expectation", [a[0] ?? .undefined, .bool(true)])
      case "describe", "context", "suite": return group(a, i, skipped: false)
      case "xdescribe", "xcontext": return group(a, i, skipped: true)
      case "it", "test", "specify": return test(a, skipped: false)
      case "xit", "xtest", "xspecify": return test(a, skipped: true)
      case "beforeEach", "before", "beforeAll": stack.last!.before.append(Hook(body: a[0] ?? .undefined, once: n != "beforeEach")); return .undefined
      case "afterEach", "after", "afterAll": stack.last!.after.append(Hook(body: a[0] ?? .undefined, once: n != "afterEach")); return .undefined
      case "String": return a[0].flatMap { v in if case .element = v { return nil }; return v.text.map(Value.string) }
      case "Number": return a[0]?.text.flatMap(Double.init).map(Value.number)
      default: return nil
      }
    }
    switch r {
    case .host("xit", _) where n == "()": return test(a, skipped: true)
    case .host("xdescribe", _) where n == "()": return group(a, i, skipped: true)
    case .host("describe", _), .host("context", _), .host("suite", _): return n == "only" ? group(a, i, skipped: false) : n == "skip" ? group(a, i, skipped: true) : nil
    case .host("it", _), .host("test", _): return n == "only" ? test(a, skipped: false) : n == "skip" ? test(a, skipped: true) : nil
    case .host("console", _): i.emit(.runtime("a log line")); return .undefined
    case .host("expect", _), .host("expect.not", _):
      if ["stringContaining", "any", "anything", "stringMatching", "arrayContaining", "objectContaining"].contains(n) { return .host("matcher.\(n)", [a[0] ?? .undefined]) }
      return nil
    case let .host("expectation", v): expectation(v[0], v[1].truth ?? true, n, a, i); return .undefined
    case .host("driver", _): return driver(n, a, i)
    case let .host(s, _) where s.hasPrefix("driver."): return .unknown("\(s).\(n)(…)")
    case let .host("elements", v):
      if case let .element(e) = v[0], n == "length" || n == "getElements" { return .unknown("a list of \(e.name)") }
      return nil
    case let .element(e): return element(e, n, a, i)
    default: return nil
    }
  }

  private func select(_ parent: UIElementRef?, _ a: CallArguments, _ i: Interpreter) -> Value? {
    guard let s = a[0] else { return nil }
    if case .element = s { return s }
    guard let t = s.text else { return .element(UIElementRef(kind: .any, name: i.describe(s), unusable: "a selector built at run time: \(i.describe(s))")) }
    var e = Self.element(t)
    // `$('~Login')` inside `class TabBar` is a tab.
    if e.kind == .id, i.callers.last?.range(of: "tab_?bar", options: [.regularExpression, .caseInsensitive]) != nil, e.name.range(of: "[-_]", options: .regularExpression) == nil { e.role = "tab" }
    return .element(e)
  }

  private func group(_ a: CallArguments, _ i: Interpreter, skipped: Bool) -> Value {
    let g = TestGroup(a[0]?.text ?? "tests")
    stack.last!.groups.append(g)
    stack.append(g)
    defer { stack.removeLast() }
    _ = i.callFunction(a[1])
    if skipped { func skip(_ g: TestGroup) { g.tests = g.tests.map { ($0.name, nil) }; g.groups.forEach(skip) }; skip(g) }
    return .undefined
  }
  private func test(_ a: CallArguments, skipped: Bool) -> Value {
    stack.last!.tests.append((a[0]?.text ?? "test", skipped ? nil : a.count > 1 ? a[1] : nil))
    return .undefined
  }

  private func driver(_ n: String, _ a: CallArguments, _ i: Interpreter) -> Value? {
    switch n {
    case "$": return select(nil, a, i)
    case "$$": return select(nil, a, i).map { .host("elements", [$0]) }
    case "isKeyboardShown": return .condition(.keyboard)
    case "hideKeyboard": i.emit(.runtime("the runtime handles the keyboard")); return .undefined
    case "pause":
      guard case let .number(ms)? = a[0] else { return nil }
      i.emit(.step(.action, "I wait \((.number(ms / 1000) as Value).text ?? "1") second\(ms == 1000 ? "" : "s")"))
      return .undefined
    case "back": i.emit(.step(.action, "I go back")); return .undefined
    case "saveScreenshot", "takeScreenshot": i.emit(.runtime("every step keeps a screenshot")); return .undefined
    case "waitUntil":
      let v = i.callFunction(a[0])
      i.assert(v)
      return .undefined
    case "acceptAlert": i.todo("accepts an alert: name the button to tap"); return .undefined
    case "dismissAlert": i.todo("dismisses an alert: name the button to tap"); return .undefined
    case "getAlertText": return .textOf(UIElementRef(kind: .alert, name: "alert"))
    case "isAlertOpen": return .condition(.exists(UIElementRef(kind: .alert, name: "alert"), true))
    case "swipe":
      if case let .object(o)? = a[0], let d = o["direction"]?.text, ["up", "down", "left", "right"].contains(d) { i.emit(.step(.action, "I swipe \(d)")); return .undefined }
      return nil
    default: return nil
    }
  }

  private func element(_ e: UIElementRef, _ n: String, _ a: CallArguments, _ i: Interpreter) -> Value? {
    var e = e
    func options(_ k: String) -> Bool? { if case let .object(o)? = a[0] { return o[k]?.truth }; return nil }
    switch n {
    case "click", "tap": if a.count > 0 { e.rest.append("options of the tap: \(i.describe(a[0]))") }; i.tap(e); return .undefined
    case "setValue": i.type(e, a[0]); return .undefined
    case "addValue": if e.unusable == nil { e.rest.append("adds to the text that is already there") }; i.type(e, a[0]); return .undefined
    case "clearValue": i.clear(e); return .undefined
    case "waitForDisplayed", "waitForExist":
      i.check(.exists(e, !(options("reverse") ?? false))); return .undefined
    case "waitForEnabled", "waitForClickable": i.emit(.runtime("the runtime waits for its target")); return .undefined
    case "isDisplayed", "isExisting", "isDisplayedInViewport": return .condition(.exists(e, true))
    case "isEnabled", "isSelected", "isFocused": return .condition(.other("\(n) of \(e.name)"))
    case "getText", "getValue": return .textOf(e)
    case "getAttribute":
      if let k = a[0]?.text, ["checked", "value", "text", "label", "name"].contains(k) { return .textOf(e) }
      return .unknown("an attribute of \(e.name): \(i.describe(a[0]))")
    case "scrollIntoView":
      i.emit(e.unusable == nil ? .runtime("scrolls to the element; on a small screen add `I scroll down`") : .todo(e.unusable!, check: false)); return .undefined
    case "$": return select(e, a, i)
    case "$$": return select(e, a, i).map { .host("elements", [$0]) }
    case "getElement": return .element(e)
    default: return nil
    }
  }

  private func expectation(_ v: Value, _ positive: Bool, _ n: String, _ a: CallArguments, _ i: Interpreter) {
    func wanted() -> (String, Bool)? {          // text, contains
      if case let .host(m, x)? = a[0] { return m == "matcher.stringContaining" ? x[0].text.map { ($0, true) } : nil }
      if case .unknown? = a[0] { return nil }
      var contains = false
      if case let .object(o)? = a[1] { contains = o["containing"]?.truth ?? false }
      return a[0]?.text.map { ($0, contains) }
    }
    func compare(_ e: UIElementRef, contains: Bool) {
      guard let (t, c) = wanted() else { i.todo("the expected text is not a plain text: \(i.describe(a[0]))", check: true); return }
      i.check(.text(e, t, exact: !(contains || c), positive))
    }
    switch n {
    case "toBeDisplayed", "toExist", "toBeExisting", "toBePresent", "toBeDisplayedInViewport":
      if case let .element(e) = v { i.check(.exists(e, positive)); return }
    case "toHaveText", "toHaveValue":
      if case let .element(e) = v { compare(e, contains: false); return }
    case "toHaveTextContaining", "toHaveValueContaining":
      if case let .element(e) = v { compare(e, contains: true); return }
    case "toContain", "toMatch":
      if case let .textOf(e) = v { compare(e, contains: true); return }
      if let t = v.text, let w = a[0]?.text { i.assert(.bool(t.contains(w)), positive); return }
    case "toBe", "toEqual", "toStrictEqual":
      if case let .textOf(e) = v { compare(e, contains: false); return }
      if case let .host(m, x)? = a[0], m.hasPrefix("matcher."), v.text != nil { _ = x; break }
      switch i.equal(v, a[0] ?? .undefined) {
      case .unknown: break
      case let r: i.assert(r, positive); return
      }
    case "toBeTruthy", "toBeTrue": i.assert(v, positive); return
    case "toBeFalsy", "toBeFalse": i.assert(v, !positive); return
    default: break
    }
    i.todo("an expectation without playbook form: \(positive ? "" : "not.")\(n) on \(i.describe(v))", check: true)
  }
}
