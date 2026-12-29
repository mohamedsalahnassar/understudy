// Drives an iOS simulator through `simctl` and our XCTest helper (companion/ios). It reads no Mac
// window, so it needs no macOS permission and no simulator window.
import CoreGraphics
import Foundation
import ImageIO
import os
import UnderstudyCore

public final class XCTestDriver: DeviceDriver, @unchecked Sendable {
  public let info: DeviceInfo
  private let size: Point, appPath: String?
  private let helper: IOSTestHelper
  private static let log = Logger(subsystem: Brand.bundleIdentifier, category: "xctest")
  private let lock = NSLock()
  private var last: UITree?, keyboardTop: Double?, app: String?, front: String?
  private var pid: pid_t?                     // of the app under test: a simulator's apps are processes of this Mac
  private var launchedAt = Date()
  private var wheels: [Rect] = []
  private var knobs: [Int: Point] = [:]
  /// The helper's number of the last read, and which of its nodes each element was.
  private var read = 0, nodeOf: [String: Int] = [:], shortFields: Set<String> = []

  init(info: DeviceInfo, portraitSize: Point, appPath: String?, allowHelper: @escaping @Sendable () throws -> Void) {
    self.info = info; size = portraitSize; self.appPath = appPath
    helper = IOSTestHelper.shared(udid: info.id, allow: allowHelper)
    app = SimulatorApp.lastFront(device: info.id)
  }

  func start() async throws {
    let folder = (try? await Shell.run(["xcode-select", "-p"]))?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    _ = SimKeyboard.connect(info.id, developerDir: ProcessInfo.processInfo.environment["DEVELOPER_DIR"] ?? folder)
    guard await helper.ensureRunning().ok else { throw UnderstudyError("device.helper", "the test helper on \(info.name) \(helper.failure ?? "did not start")") }
  }

  private static let homeScreen = "com.apple.springboard"
  private var bundle: String { lock.withLock { app } ?? Self.homeScreen }

  private func call(_ cmd: String, _ more: [String: Any] = [:], timeoutMs: Double = 20_000) async throws -> [String: Any] {
    var body = more; body["cmd"] = cmd; body["bundle"] = bundle
    let t0 = Clock.monoMs()
    defer { if Clock.monoMs() - t0 > 2_000 { Self.log.notice("slow \(cmd, privacy: .public) \(Int(Clock.monoMs() - t0)) ms") } }
    // Ended meanwhile (idle, or by another session): once more, and the app back in front.
    let h = await helper.ensureRunning()
    guard h.ok else { throw UnderstudyError("device.helper", "the test helper on \(info.name) \(helper.failure ?? "did not start")") }
    if h.started { await helper.restoreFront(bundle) }
    guard let r = await helper.call(body, timeoutMs: timeoutMs) else { throw UnderstudyError("device.helper", "no answer to \(cmd) within \(Int(timeoutMs / 1000)) s") }
    if let e = r["error"] as? String { throw UnderstudyError("device.helper", "\(cmd): \(e)") }
    return r
  }

  // MARK: Lifecycle

  public func launch(appId: String, resetState: Bool, arguments: [String]) async throws {
    try await launch(appId: appId, resetState: resetState, arguments: arguments, environment: [:])
  }

  public func launch(appId: String, resetState: Bool, arguments: [String], environment: [String: String]) async throws {
    try await start()                // it may have been released, or ended by another session on this simulator
    if resetState, let appPath { try await SimulatorApp.reset(appId, device: info.id, appPath: appPath) }
    let env = environment.keys.sorted().map { "SIMCTL_CHILD_\($0)=\(environment[$0]!)" }
    let start = env + ["xcrun", "simctl", "launch", "--terminate-running-process", info.id, appId] + arguments
    let now = Date()
    var first = try await Shell.run(start)
    if first.status != 0 {
      // One of several simulators may not have the app yet.
      guard let appPath, try await Shell.run(["xcrun", "simctl", "get_app_container", info.id, appId]).status != 0 else {
        throw UnderstudyError("app.launch", "\(appId) did not start on \(info.name): \(first.stderr.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))")
      }
      try await Shell.check(["xcrun", "simctl", "install", info.id, appPath])
      first = try await Shell.check(start)
    }
    let started = Self.pid(inLaunch: first.text)
    lock.withLock { app = appId; pid = started; launchedAt = now }
    SimulatorApp.rememberFront(appId, device: info.id)
    let began = Clock.monoMs(), end = began + 30_000
    while Clock.monoMs() < end {
      // The process is new, so what it shows is its own; a prompt over it counts as well.
      if await hasStopped() { throw UnderstudyError(UnderstudyError.appStopped, "the app stopped while it was starting (\(appId))") }
      if let t = try? await snapshot(), !SimulatorApp.contentKey(t).isEmpty,
         !Self.isLaunchPicture(t) || Clock.monoMs() - began > 8_000,
         lock.withLock({ front }) == appId || t.elements.contains(where: { $0.role == "button" }) && lock.withLock({ promptShown }) { return }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw UnderstudyError("app.notReady", "\(appId) launched but showed no elements within 30 s")
  }
  private var promptShown = false

  /// Pictures only, nothing to read or to press: what an app shows while it starts. An app that is only that is ready after 8 s.
  static func isLaunchPicture(_ t: UITree) -> Bool { t.elements.allSatisfy { ["image", "other"].contains($0.role) && ($0.label ?? "").isEmpty } }

  public func terminate(appId: String) async throws { _ = try await Shell.run(["xcrun", "simctl", "terminate", info.id, appId]) }
  public func openURL(_ url: String) async throws { try await Shell.check(["xcrun", "simctl", "openurl", info.id, url], timeout: 30) }
  public func appName(_ appId: String) async -> String? {
    guard let path = (try? await Shell.run(["xcrun", "simctl", "get_app_container", info.id, appId, "app"]))?.text
      .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty, let plist = NSDictionary(contentsOfFile: path + "/Info.plist") else { return nil }
    return plist["CFBundleDisplayName"] as? String ?? plist["CFBundleName"] as? String
  }

  // MARK: Is it running?

  /// `simctl launch` answers "com.example.app: 4711".
  static func pid(inLaunch text: String) -> pid_t? {
    text.split(separator: "\n").lazy.compactMap { $0.split(separator: ":").last.flatMap { pid_t($0.trimmingCharacters(in: .whitespaces)) } }.first
  }
  /// `launchctl list` in the simulator: "4711  0  UIKitApplication:com.example.app[1a2b][rb-legacy]".
  static func pid(of app: String, inList text: String) -> pid_t? {
    text.split(separator: "\n").first { $0.contains("UIKitApplication:\(app)[") }.flatMap { $0.split(whereSeparator: \.isWhitespace).first }.flatMap { pid_t($0) }
  }

  /// The process that was launched has ended, and nothing (a link, say) has started the app again.
  private func hasStopped() async -> Bool {
    guard let old = lock.withLock({ pid }), kill(old, 0) != 0, errno == ESRCH else { return false }
    let app = bundle
    guard let list = try? await Shell.check(["xcrun", "simctl", "spawn", info.id, "launchctl", "list"], timeout: 10).text else { return true }
    guard let new = Self.pid(of: app, inList: list) else { return true }
    lock.withLock { if pid == old { pid = new } }
    return false
  }

  public func crashReport(_ appId: String) async -> CrashReport? {
    await CrashReports.newest(of: appId, device: info.id, since: lock.withLock { launchedAt }, waitMs: 10_000)
  }

  /// XCTest never returns from reading an app that ends at that very moment, and answers nothing else either. Then this
  /// is nil, and the helper is replaced. An app that had ended before is read (as the home screen) in under three seconds.
  private func readTree() async throws -> [String: Any]? {
    struct Reply: @unchecked Sendable { var body: [String: Any]? }
    do {
      return try await withThrowingTaskGroup(of: Reply.self) { group in
        group.addTask { Reply(body: try await self.call("tree")) }
        group.addTask {
          while !(await self.hasStopped()) { try await Task.sleep(nanoseconds: 200_000_000) }
          try await Task.sleep(nanoseconds: 5_000_000_000)
          self.helper.stop()
          return Reply(body: nil)
        }
        defer { group.cancelAll() }
        return try await group.next()?.body
      }
    } catch {
      if !Task.isCancelled, await hasStopped() { return nil }
      throw error
    }
  }

  // MARK: Reading

  /// `state` is the helper's `XCUIApplication.State` of the app: 1 is not running, 4 is in front.
  /// A prompt of the system lies over the app, which is then still the one being tested, unless it has stopped behind it.
  static func absence(of app: String, front: String?, prompt: Bool, state: Int?) -> AppAbsence? {
    guard app != homeScreen, let front, front != app else { return nil }
    return state == 1 ? .notRunning : prompt ? nil : .inBackground
  }

  public func snapshot() async throws -> UITree {
    let t0 = Clock.monoMs(), end = t0 + 1_500
    while true {
      let reply = try await readTree(), r = reply ?? ["front": Self.homeScreen, "state": 1]
      let nodes = (r["nodes"] as? [[String: Any]] ?? []).map(XCNode.init)
      let top = (r["keyboard"] as? NSNumber)?.doubleValue ?? .infinity, shown = top < size.y - 10
      let (elements, origin) = XCTree.build(nodes, screen: size)
      let front = r["front"] as? String, prompt = front == Self.homeScreen && nodes.first?.type == 7      // an alert
      let absence = Self.absence(of: bundle, front: front, prompt: prompt, state: (r["state"] as? NSNumber)?.intValue)
      if elements.isEmpty, absence == nil, Clock.monoMs() < end { try await Task.sleep(nanoseconds: 50_000_000); continue }
      let t = UITree(platform: .ios, screenSize: size, elements: elements, capturedAtMs: Clock.nowMs(), captureMs: Clock.monoMs() - t0, absence: absence)
      lock.withLock {
        last = t; keyboardTop = shown ? top : nil; read = (r["read"] as? NSNumber)?.intValue ?? 0; nodeOf = origin
        shortFields = Set(origin.filter { nodes[$0.value].takesText }.keys)
        self.front = front; promptShown = prompt
        knobs = XCTree.knobs(nodes)
        wheels = nodes.filter { $0.type == 39 }.map(\.frame)                         // pickerWheel
      }
      return t
    }
  }

  public func screenshot() async throws -> Screenshot {
    let t0 = Clock.monoMs()
    guard let s = try await call("png")["png"] as? String, let png = Data(base64Encoded: s), let src = CGImageSourceCreateWithData(png as CFData, nil),
          let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any], let w = p[kCGImagePropertyPixelWidth] as? Int,
          let h = p[kCGImagePropertyPixelHeight] as? Int else { throw UnderstudyError("capture.png", "the helper sent no picture") }
    return Screenshot(png: png, pixelWidth: w, pixelHeight: h, scale: Double(w) / size.x, captureMs: Clock.monoMs() - t0)
  }

  public func waitForSettle(quietMs: Int, timeoutMs: Int) async throws -> Double {
    let t0 = Clock.monoMs()
    var reference: [UInt8]?, quietSince = t0
    while true {
      guard let s = try await call("print")["print"] as? String, let d = Data(base64Encoded: s) else { throw UnderstudyError("capture.png", "no picture") }
      let now = Clock.monoMs(), fp = [UInt8](d)
      if let r = reference, !Pixels.changed(r, fp) {
        if now - quietSince >= Double(quietMs) {
          guard try await snapshot().elements.contains(where: TreeBuilder.isBusyIndicator) else { return Clock.monoMs() - t0 }
          reference = nil
        }
      } else { reference = fp; quietSince = now }
      if Clock.monoMs() - t0 >= Double(timeoutMs) { return Clock.monoMs() - t0 }
      try await Task.sleep(nanoseconds: 15_000_000)
    }
  }

  // MARK: Acting

  public func perform(_ action: DeviceAction, in tree: UITree?) async throws -> ActionOutcome {
    let t0 = Clock.monoMs()
    var o: ActionOutcome
    switch action {
    case .tapElement(let ref): o = try await touch(try await place(ref, tree), "xctest-tap")
    case .tapPoint(let p): o = try await touch(p, "xctest-tap")
    case .longPress(let ref):
      let p = Self.mid(try await place(ref, tree))
      _ = try await call("hold", ["x": p.x, "y": p.y]); o = done("xctest-hold")
    case .swipeRow(let ref, let direction):
      let y = Self.mid(try await place(ref, tree)).y
      let (from, to) = direction == "right" ? (size.x * 0.15, size.x * 0.6) : (size.x * 0.85, size.x * 0.4)
      _ = try await call("drag", ["x": from, "y": y, "toX": to]); o = done("xctest-drag")
    case .typeText(let ref, let text): o = try await type(text, ref, tree)
    case .clearText(let ref): o = try await type("", ref, tree)
    case .swipe(let a, let b, let ms): o = try await slide(a, b, speed: hypot(b.x - a.x, b.y - a.y) / Double(max(ms, 50)) * 1000)
    case .scroll(let direction): o = try await scroll(direction)
    case .pressKey(let key): o = try await press(key)
    case .wait(let ms): try await Task.sleep(nanoseconds: UInt64(max(0, ms)) * 1_000_000); o = done("wait")
    }
    o.injectMs = Clock.monoMs() - t0
    return o
  }

  private func done(_ channel: String, _ error: String? = nil) -> ActionOutcome { ActionOutcome(ok: error == nil, channel: channel, injectMs: 0, error: error) }
  private static func mid(_ e: UIElement) -> Point { Point(x: e.frame.midX, y: e.frame.midY) }

  /// Where the element is now. Refs belong to one read, so an older tree's element is found again by what it is.
  private func place(_ ref: String, _ tree: UITree?) async throws -> UIElement {
    guard let want = (tree ?? lock.withLock { last })?.element(ref) else { throw UnderstudyError("ref.unknown", "no element @\(ref) in the last snapshot") }
    guard let now = SimulatorApp.match(want, in: try await snapshot().elements) else {
      throw UnderstudyError("ref.stale", "@\(ref) \(want.role) \"\(want.label ?? want.identifier ?? "")\" is no longer on screen")
    }
    return now
  }

  private func touch(_ e: UIElement, _ channel: String) async throws -> ActionOutcome {
    // The keyboard is there because of this driver's own typing, and may lie over what is meant next.
    let (n, read, top) = lock.withLock { (nodeOf[e.ref], self.read, keyboardTop) }
    if let top, Self.mid(e).y >= top {
      guard let n else { throw UnderstudyError("ref.unknown", "no element @\(e.ref)") }
      _ = try await call("act", ["n": n, "read": read])
      return done("xctest-press")
    }
    return try await touch(n.flatMap { n in lock.withLock { knobs[n] } } ?? Self.mid(e), channel)
  }
  private func touch(_ p: Point, _ channel: String) async throws -> ActionOutcome {
    _ = try await call("touch", ["x": p.x, "y": p.y, "front": lock.withLock { front } ?? bundle])
    return done(channel)
  }

  private func type(_ text: String, _ ref: String?, _ tree: UITree?) async throws -> ActionOutcome {
    let field: UIElement
    if let ref { field = try await place(ref, tree) } else {
      let fields = try await snapshot().elements.filter { $0.role == "textField" || $0.role == "secureTextField" }
      guard fields.count == 1 else { throw UnderstudyError("type.noFocus", "no single text field; pass the field to type into") }
      field = fields[0]
    }
    if text.isEmpty, (field.value ?? "").isEmpty { return done("xctest-type") }
    // Straight into the field. One of several lines shows such a text but never tells its app, so that one gets the keys.
    let (n, read, short) = lock.withLock { (nodeOf[field.ref], self.read, shortFields.contains(field.ref)) }
    let already = Self.holders(of: text, in: lock.withLock { last?.elements ?? [] })
    if let n, short, (try? await call("set", ["n": n, "read": read, "text": text])) != nil, try await holds(text, field, already) { return done("xctest-set") }
    var held = (Self.find(field, in: try await snapshot().elements) ?? field).value ?? ""
    for attempt in 1...2 {
      let others = lock.withLock { last?.elements ?? [] }.filter { $0.ref != field.ref }.map(\.frame)
      let now = Self.find(field, in: lock.withLock { last?.elements ?? [] }) ?? field
      let at = SimulatorApp.freeSpot(in: now.frame, among: others) ?? Self.mid(now)
      _ = try await call("type", ["x": at.x, "y": at.y, "text": text, "delete": held.count, "steady": true], timeoutMs: 30_000)
      if try await holds(text, field, already) { return done(attempt == 1 ? "xctest-type" : "xctest-type-again") }
      held = (Self.find(field, in: lock.withLock { last?.elements ?? [] }) ?? field).value ?? ""
    }
    return done("xctest-type", "the field did not take the text")
  }

  /// The field after typing. One named by its hint loses that name with the first letter, and the empty row a form adds
  /// below then has it: the field in the same place goes first.
  static func find(_ field: UIElement, in elements: [UIElement]) -> UIElement? {
    elements.first { $0.role == field.role && $0.identifier == field.identifier && abs($0.frame.x - field.frame.x) < 4 && abs($0.frame.y - field.frame.y) < 4 }
      ?? SimulatorApp.match(field, in: elements)
  }
  private static func has(_ text: String, _ e: UIElement) -> Bool {
    let v = e.value ?? ""
    return SimulatorApp.typed(v) == SimulatorApp.typed(text) || e.role == "secureTextField" && v.count == text.count
  }
  static func holders(of text: String, in elements: [UIElement]) -> Int { elements.filter { $0.role == "textField" && has(text, $0) }.count }

  /// Whether the field holds the text within a second. The page may have moved for the keyboard, so one field more that
  /// holds it than `already` did counts as well.
  private func holds(_ text: String, _ field: UIElement, _ already: Int) async throws -> Bool {
    let end = Clock.monoMs() + 1_000
    repeat {
      let now = try await snapshot().elements
      if let f = Self.find(field, in: now), Self.has(text, f) { return true }
      if !text.isEmpty, Self.holders(of: text, in: now) > already { return true }
      try await Task.sleep(nanoseconds: 50_000_000)
    } while Clock.monoMs() < end
    return false
  }

  private func press(_ key: String) async throws -> ActionOutcome {
    switch key.lowercased() {
    case "return", "enter": _ = try await call("keys", ["text": "\n"]); return done("xctest-key")
    case "home": _ = try await call("home"); return done("xctest-home")
    case "back":
      let t = try await snapshot()
      guard let b = t.elements.first(where: { $0.identifier == "BackButton" })
              ?? t.elements.first(where: { $0.role == "button" && $0.frame.x < 40 && $0.frame.y < size.y * 0.15 }) else { return done("xctest-tap", "no back button on this screen") }
      return try await touch(Self.mid(b), "xctest-tap")
    default: return done("none", "unknown key \(key)")
    }
  }

  private func slide(_ a: Point, _ b: Point, speed: Double, rest: Double = 0) async throws -> ActionOutcome {
    _ = try await call("slide", ["x": a.x, "y": a.y, "toX": b.x, "toY": b.y, "speed": speed, "rest": rest]); return done("xctest-drag")
  }

  private func scroll(_ direction: String) async throws -> ActionOutcome {
    _ = try await snapshot()
    let (cx, cy) = (size.x / 2, size.y / 2), (dx, dy) = (size.x * 0.35, size.y * 0.3)
    // An open picker: "down" is the next row of its only wheel.
    let open = lock.withLock { wheels }
    if open.count == 1, ["down", "up"].contains(direction.lowercased()) {
      let w = open[0]
      return try await touch(Point(x: w.midX, y: w.midY + (direction.lowercased() == "down" ? 34 : -34)), "xctest-wheel")
    }
    switch direction.lowercased() {
    case "down": return try await slide(Point(x: cx, y: cy + dy), Point(x: cx, y: cy - dy), speed: 1200, rest: 0.1)
    case "up": return try await slide(Point(x: cx, y: cy - dy), Point(x: cx, y: cy + dy), speed: 1200, rest: 0.1)
    case "left": return try await slide(Point(x: cx - dx, y: cy), Point(x: cx + dx, y: cy), speed: 1500)
    case "right": return try await slide(Point(x: cx + dx, y: cy), Point(x: cx - dx, y: cy), speed: 1500)
    default: return done("none", "unknown scroll direction \(direction)")
    }
  }
}

/// One element as the helper sends it.
struct XCNode {
  var type: Int, parent: Int, label: String?, id: String?, value: String?, hint: String?, enabled: Bool, selected: Bool, frame: Rect, className: String?
  init(_ d: [String: Any]) {
    func n(_ k: String) -> Double { ((d[k] as? NSNumber)?.doubleValue ?? 0) }
    func r(_ k: String) -> Double { (n(k) * 10).rounded() / 10 }
    type = Int(n("t")); parent = Int(n("p"))
    label = d["l"] as? String; id = d["i"] as? String; value = d["v"] as? String; hint = d["hint"] as? String
    enabled = d["off"] == nil; selected = d["sel"] != nil; className = d["c"] as? String
    frame = Rect(x: r("x"), y: r("y"), width: r("w"), height: r("h"))
  }
  /// A single-line field tells its app when its text is set through accessibility. A text view shows the text and keeps
  /// it to itself, and so may any other class.
  var takesText: Bool { className?.contains("TextField") == true }
}

/// XCTest's elements as the tree the engine works with: what a person can see, with the names and roles of `TreeBuilder`.
enum XCTree {
  // XCUIElement.ElementType raw values
  static func role(_ t: Int, inTabBar: Bool) -> String {
    switch t {
    case 9, 10, 13, 14, 16, 17: return inTabBar ? "tab" : "button"      // button, radio, pop-up, menu button
    case 12, 40, 41: return "switch"                             // switch, toggle, check box
    case 48: return "text"
    case 49, 45, 52: return "textField"                          // field, search field, text view
    case 50: return "secureTextField"
    case 75: return "cell"
    case 80: return "tab"
    case 43: return "image"
    case 39: return "other"
    case 42: return "link"
    default: return "other"
    }
  }

  /// Where to touch a switch that is as wide as its row: its middle is the label, and a touch there does nothing. SwiftUI
  /// puts the real switch inside; without one it is taken to be at the far end.
  static func knobs(_ nodes: [XCNode]) -> [Int: Point] {
    var out: [Int: Point] = [:]
    func isSwitch(_ n: XCNode) -> Bool { n.type == 40 || n.type == 41 }
    for (i, n) in nodes.enumerated() where isSwitch(n) && n.frame.width > 90 {
      var p = n.parent
      while p >= 0, !isSwitch(nodes[p]) { p = nodes[p].parent }
      if p >= 0 { continue }                                      // the inner one of a pair
      let inner = nodes.indices.first { j in
        guard j != i, isSwitch(nodes[j]), nodes[j].frame.width <= 90, nodes[j].frame.width > 0 else { return false }
        var q = nodes[j].parent
        while q >= 0, q != i { q = nodes[q].parent }
        return q == i
      }
      out[i] = inner.map { Point(x: nodes[$0].frame.midX, y: nodes[$0].frame.midY) } ?? Point(x: n.frame.x + n.frame.width - 28, y: n.frame.midY)
    }
    return out
  }

  static func build(_ nodes: [XCNode], screen: Point) -> (elements: [UIElement], origin: [String: Int]) {
    var kids: [Int: [Int]] = [:]
    for (i, n) in nodes.enumerated() { kids[n.parent, default: []].append(i) }
    var out: [UIElement] = [], selected: Set<String> = [], origin: [String: Int] = [:]

    /// Refs of what became of a node: itself, or its children when it is only a box.
    func visit(_ i: Int, _ tabBar: Bool) -> [String] {
      let n = nodes[i], tabBar = tabBar || n.type == 22
      let role = role(n.type, inTabBar: tabBar)
      var label = n.label, id = n.id, value = n.value
      let children = kids[i] ?? []
      let single = ["button", "tab", "switch", "link", "textField", "secureTextField", "text"].contains(role)
      if role == "other" {
        // A scroll bar tells its place as "0%".
        if children.isEmpty, id == nil, value?.range(of: "^[0-9]+\\s?%$", options: .regularExpression) != nil, n.type == 1 { return [] }
        // A box repeats what is in it, and a toolbar only says that it is one.
        if n.type == 24, label == id { label = nil; id = nil }
        if !children.isEmpty, n.type != 1 || n.frame.height > screen.y / 2 || !saysMore(label, than: i) { label = nil }
        if n.type == 36 { label = nil; id = nil; value = "1" }      // a spinner
        else if label == nil, id == nil, n.type != 39 { return children.flatMap { visit($0, tabBar) } }
      }
      if role == "textField" || role == "secureTextField" {
        if value == n.hint || value == label { value = nil }
        if label == nil { label = n.hint }
      }
      if value == label { value = nil }
      if role == "tab" || role == "button" { value = n.selected && role == "tab" ? "selected" : value }
      let ref = "x\(out.count + 1)", at = out.count
      out.append(UIElement(ref: ref, role: role, label: label, identifier: id, value: value, frame: n.frame, enabled: n.enabled))
      origin[ref] = i
      if n.selected { selected.insert(ref) }
      if single {
        if role != "text", label == nil, id == nil { out[at].label = inner(i) }
      } else { out[at].children = children.flatMap { visit($0, tabBar) } }
      return [ref]
    }
    /// The app gave the box a name of its own, "Recipe: Soup. Ingredients: Water" over the texts "Soup" and "Water".
    func saysMore(_ label: String?, than i: Int) -> Bool {
      guard var rest = label else { return false }
      var names: [String] = []
      func walk(_ i: Int) { for c in kids[i] ?? [] { names += [nodes[c].label, nodes[c].id, nodes[c].value].compactMap { $0 }; walk(c) } }
      walk(i)
      for n in names.sorted(by: { $0.count > $1.count }) where !n.isEmpty { rest = rest.replacingOccurrences(of: n, with: " ") }
      return !names.isEmpty && rest.contains(where: \.isLetter)
    }
    func inner(_ i: Int) -> String? {
      var names: [String] = []
      func walk(_ i: Int) { for c in kids[i] ?? [] { if let l = nodes[c].label ?? nodes[c].id, !names.contains(l) { names.append(l) }; walk(c) } }
      walk(i)
      return names.count == 1 ? names[0] : nil
    }
    for i in kids[-1] ?? [] { _ = visit(i, false) }
    TreeBuilder.markTabs(&out, selected, height: screen.y)
    var kept = TreeBuilder.visible(out, screen: screen).filter { $0.frame.width > 0 && $0.frame.height > 0 || !$0.children.isEmpty }
    let refs = Set(kept.map(\.ref))
    for i in kept.indices { kept[i].children.removeAll { !refs.contains($0) } }
    return (kept, origin)
  }
}
