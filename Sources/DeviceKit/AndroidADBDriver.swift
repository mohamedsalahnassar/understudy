// Drives an Android device or emulator with plain adb: `uiautomator dump`, `input`, `screencap`.
// `uiautomator dump` waits for one idle second, so a fresh snapshot costs about 2 s (see docs/development/drivers.md).
// When the companion AccessibilityService answers (AndroidCompanion), it reads the tree (a few ms), acts on nodes, types
// with ACTION_SET_TEXT and tells when the screen stopped changing; every one of those falls back to the adb path.
import CoreGraphics
import Foundation
import ImageIO
import UnderstudyCore

public final class AndroidADBDriver: DeviceDriver, @unchecked Sendable {
  public let info: DeviceInfo
  private let adb: String, apkPath: String?
  private let screenPx: Point, density: Double

  /// The launch that is being tested. `since` is the device's clock.
  private struct Launch { var app: String, since: String, home: String?; var process: AndroidProcess?, lookedAt = -1e9 }
  private var storedLaunch: Launch?
  private var launched: Launch? {
    get { lock.withLock { storedLaunch } }
    set { lock.withLock { storedLaunch = newValue } }
  }

  struct Capture {
    var tree: UITree; var focusedRef: String?; var screenHash: String?; var doneAt: Double
    /// Companion captures only: where each element lives on the device.
    var targets: [String: AndroidTree.Target] = [:]
    var packages: Set<String> = []
  }
  private let lock = NSLock()
  private var storedCompanion: CompanionClient?
  /// nil when there is no companion, or after it stopped answering (the adb path then takes over for good).
  private var companion: CompanionClient? {
    get { lock.withLock { storedCompanion } }
    set { lock.withLock { storedCompanion = newValue } }
  }
  /// Whether the companion carries this device's snapshots, actions and settle signal.
  /// The last read found no window at all; when the companion was last restarted for that.
  private var blind = false, restartedAt = -1e9
  public var usesCompanion: Bool { companion != nil }
  private var stored: Capture?
  private var last: Capture? {
    get { lock.withLock { stored } }
    set { lock.withLock { stored = newValue } }
  }

  init(info: DeviceInfo, adb: String, apkPath: String?) async throws {
    self.info = info; self.adb = adb; self.apkPath = apkPath
    // "Physical size: 1080x2424", optionally followed by "Override size: …", which wins.
    let out = try await Shell.check([adb, "-s", info.id, "shell", "wm size; wm density"], timeout: 20).text
    func last(_ key: String) -> [Double] {
      out.split(separator: "\n").last { $0.contains(key) }?.split(separator: ":").last?.split(separator: "x")
        .compactMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? []
    }
    let size = last("size:"), dpi = last("density:")
    guard size.count == 2, let d = dpi.first, d > 0 else { throw UnderstudyError("android.display", "cannot read the display size of \(info.id)") }
    screenPx = Point(x: size[0], y: size[1]); density = d / 160
    companion = await AndroidCompanion.attach(adb: adb, serial: info.id)
  }

  // MARK: Companion

  private func ask(_ message: [String: Any]) async -> [String: Any]? {
    guard let c = companion else { return nil }
    if let r = try? await c.request(message) { return r }
    // One reconnect (the forward or the service may have been restarted by an install); then give up on the companion.
    if let again = await AndroidCompanion.attach(adb: adb, serial: info.id) {
      companion = again
      if let r = try? await again.request(message) { return r }
    }
    companion = nil
    return nil
  }

  /// `<PREFIX>_COMPANION_TRACE=1` says on stderr why the companion was not used.
  private static func trace(_ s: String) {
    if ProcessInfo.processInfo.environment[AndroidCompanion.envName("COMPANION_TRACE")] != nil { FileHandle.standardError.write(Data(("companion: " + s + "\n").utf8)) }
  }

  /// The companion's tree. A service that goes on seeing no window is restarted: after a permission dialog it was seen to
  /// stay that way, every read then falling back to `uiautomator dump`, which keeps the service away again.
  private func companionCapture(since t0: Double) async -> Capture? {
    if let c = await companionRead(since: t0) { return c }
    guard blind, companion != nil, Clock.monoMs() - restartedAt > 15_000 else { return nil }
    restartedAt = Clock.monoMs()
    Self.trace("restarting the companion, which sees no window")
    await AndroidCompanion.stop(adb: adb, serial: info.id)
    companion = await AndroidCompanion.attach(adb: adb, serial: info.id)
    return await companionRead(since: t0)
  }

  /// The tree as the companion sees it, nil when it is not there or the system has no window to show right now.
  private func companionRead(since t0: Double) async -> Capture? {
    blind = false
    // Right after a `uiautomator dump` the system keeps accessibility services away for a few seconds: no windows at all.
    var reply: [String: Any]?
    for attempt in 0..<40 {
      reply = await ask(["op": "tree"])
      guard let r = reply, r["ok"] as? Bool == true else { Self.trace("tree: no answer"); return nil }
      if !((r["windows"] as? [Any]) ?? []).isEmpty { break }
      if attempt >= 3, Self.isKeptFromIt(r, last: last) { Self.trace("tree: a window it may not read"); return nil }
      if attempt == 39 { Self.trace("tree: no windows for 4 s"); blind = true; return nil }
      try? await Task.sleep(nanoseconds: 100_000_000)
    }
    guard let r = reply else { return nil }
    let parsed = Result { try AndroidTree(companion: r, density: density, screenPx: screenPx) }
    guard case .success(let t) = parsed, !t.elements.isEmpty else { Self.trace("tree: \(parsed)"); return nil }
    let now = Clock.monoMs()
    let c = Capture(tree: UITree(platform: .android, screenSize: t.screen, elements: t.elements, capturedAtMs: Clock.nowMs(), captureMs: now - t0),
                    focusedRef: t.focusedRef, screenHash: nil, doneAt: now, targets: t.targets, packages: t.packages)
    last = c
    return c
  }

  /// The only window on screen gives the companion no content. Android does that with permission prompts, on purpose, so waiting or
  /// restarting is no use and `uiautomator dump` reads it. A new window is like that for a moment too, hence the few tries before.
  /// When the last dump showed no prompt, it is the service that is stuck: false, so that it is waited for and restarted.
  static func isKeptFromIt(_ reply: [String: Any], last: Capture?) -> Bool {
    guard (reply["hidden"] as? Int ?? 0) > 0, ((reply["windows"] as? [Any]) ?? []).isEmpty else { return false }
    guard let last, last.targets.isEmpty else { return true }
    return last.tree.elements.contains { $0.identifier?.hasPrefix("permission_") == true }
  }

  // MARK: Is it running?

  private func lookAtProcess() async {
    guard let l = launched, let out = try? await shell(AndroidProcess.script(app: Self.quoted(l.app), since: l.since), timeout: 10).text else { return }
    let now = AndroidProcess(answer: out, app: l.app)
    lock.withLock {
      guard storedLaunch?.since == l.since else { return }       // started again meanwhile
      storedLaunch?.process = now ?? l.process; storedLaunch?.lookedAt = Clock.monoMs()
    }
  }

  /// Looks at the process only when the screen isn't the app's, or when nobody has looked for a while.
  private func absence(_ shown: Set<String>) async -> AppAbsence? {
    guard let l = launched else { return nil }
    let elsewhere = !shown.isEmpty && !shown.contains(l.app)
    if l.process?.crashed != true, Clock.monoMs() - l.lookedAt > (elsewhere ? 300 : 1_500) { await lookAtProcess() }
    return AndroidProcess.absence(of: l.app, shown: shown, home: l.home, process: launched?.process)
  }

  public func crashReport(_ appId: String) async -> CrashReport? {
    guard let l = launched, l.app == appId else { return nil }
    let end = Clock.monoMs() + 3_000
    while true {
      if let log = try? await shell("logcat -b crash -d -v threadtime -T \(Self.quoted(l.since))", timeout: 10).text, let c = AndroidProcess.crash(of: appId, in: log) {
        return CrashReport(summary: AndroidProcess.summary(c, app: appId), text: c.joined(separator: "\n") + "\n", fileExtension: "txt")
      }
      guard Clock.monoMs() < end, !Task.isCancelled else { return nil }
      try? await Task.sleep(nanoseconds: 500_000_000)
    }
  }

  // MARK: adb

  private func shell(_ script: String, timeout: Double = 30) async throws -> Shell.Output {
    try await Shell.run([adb, "-s", info.id, "exec-out", script], timeout: timeout)
  }
  /// Script on stdin: typed text (passwords) never shows up in a process list or an error message.
  private func inject(_ script: String) async throws {
    let r = try await Shell.run([adb, "-s", info.id, "shell", "sh"], stdin: Data(("set -e\n" + script + "\n").utf8), timeout: 60)
    guard r.status == 0 else { throw UnderstudyError("android.input", "adb input failed with exit \(r.status)") }
  }
  static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
  private func px(_ p: Point) -> String { "\(Int((p.x * density).rounded())) \(Int((p.y * density).rounded()))" }

  // MARK: Snapshot

  private static let hash = "screencap | md5sum"
  /// A screen that has not changed by one pixel since the last dump is not dumped again. Short-lived, because windows
  /// marked secure always capture as black and would look unchanged.
  private static let reuseMs = 2_000.0

  public func snapshot() async throws -> UITree {
    var tree = try await read()
    tree.absence = await absence(last?.packages ?? [])
    return tree
  }

  private func read() async throws -> UITree {
    let t0 = Clock.monoMs()
    if let c = await companionCapture(since: t0) { return c.tree }
    if let l = last, let h = l.screenHash, t0 - l.doneAt < Self.reuseMs,
       try await shell(Self.hash).text.trimmingCharacters(in: .whitespacesAndNewlines) == h {
      var tree = l.tree
      tree.captureMs = Clock.monoMs() - t0
      return tree  // same capturedAtMs: refs stay valid
    }
    return try await dump(since: t0).tree
  }

  /// A fresh read of the screen: from the companion when it answers, else `uiautomator dump`.
  private func dump(since t0: Double) async throws -> Capture {
    if let c = await companionCapture(since: t0) { return c }
    return try await uiautomatorDump(since: t0)
  }

  private func uiautomatorDump(since t0: Double) async throws -> Capture {
    var detail = ""
    for _ in 0..<4 {
      let r = try await shell("\(Self.hash); uiautomator dump /dev/tty 2>&1; echo; \(Self.hash)", timeout: 45)
      let hashes = r.text.split(separator: "\n").filter { $0.hasSuffix(" -") }.map { $0.trimmingCharacters(in: .whitespaces) }
      if r.text.contains("</hierarchy>") {
        let t = try AndroidTree(xml: r.text, density: density, screenPx: screenPx), now = Clock.monoMs()
        let c = Capture(tree: UITree(platform: .android, screenSize: t.screen, elements: t.elements, capturedAtMs: Clock.nowMs(), captureMs: now - t0),
                        focusedRef: t.focusedRef, screenHash: hashes.count == 2 && hashes[0] == hashes[1] ? hashes[0] : nil, doneAt: now, packages: t.packages)
        last = c
        return c
      }
      // "could not get idle state" = something keeps animating; "Killed" = another tool holds the one UiAutomation connection.
      detail = r.text.split(separator: "\n").first { $0.contains("ERROR") || $0.contains("Killed") || $0.contains("xception") }.map(String.init) ?? r.stderr
      try await Task.sleep(nanoseconds: 300_000_000)
    }
    throw UnderstudyError("android.dump", "uiautomator could not read the screen: \(detail.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))")
  }

  // MARK: Pixels

  private func capturePNG() async throws -> (png: Data, image: CGImage) {
    let r = try await shell("screencap -p")
    // Devices with several displays print a warning before the image.
    guard let start = r.stdout.range(of: Data([0x89, 0x50, 0x4E, 0x47]))?.lowerBound else { throw UnderstudyError("capture.png", "screencap returned no image") }
    let png = r.stdout.subdata(in: start..<r.stdout.endIndex)
    guard let src = CGImageSourceCreateWithData(png as CFData, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
      throw UnderstudyError("capture.png", "screencap returned a broken image")
    }
    return (png, img)
  }

  public func screenshot() async throws -> Screenshot {
    let t0 = Clock.monoMs()
    let (png, img) = try await capturePNG()
    return Screenshot(png: png, pixelWidth: img.width, pixelHeight: img.height, scale: density, captureMs: Clock.monoMs() - t0)
  }

  public func foregroundApp() async -> String? {
    guard let out = try? await shell("dumpsys activity activities | grep -m1 -E 'topResumedActivity|mResumedActivity'").text,
          let r = out.range(of: #"[A-Za-z0-9_.]+/"#, options: .regularExpression) else { return nil }
    return String(out[r].dropLast())
  }

  public func permissionRequester() async -> String? {
    guard let out = try? await shell("dumpsys activity activities").text else { return nil }
    return Self.requester(out)
  }

  /// The permission dialog in front is an activity of the permission controller; the system records which app started it.
  static func requester(_ dump: String) -> String? {
    let lines = dump.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
    guard let top = lines.first(where: { $0.hasPrefix("topResumedActivity=") || $0.hasPrefix("mResumedActivity") }),
          top.contains("permissioncontroller/"), top.contains("GrantPermissionsActivity"),
          let r = top.range(of: #"ActivityRecord\{[0-9a-f]+ "#, options: .regularExpression) else { return nil }
    let record = String(top[r])
    guard let at = lines.firstIndex(where: { $0.hasPrefix("* Hist") && $0.contains(record) }) else { return nil }
    for line in lines[(at + 1)...] {
      if line.hasPrefix("* ") { break }
      if let f = line.range(of: #"launchedFromPackage=[A-Za-z0-9_.]+"#, options: .regularExpression) {
        return String(line[f].dropFirst("launchedFromPackage=".count))
      }
    }
    return nil
  }

  /// A look at the app's process takes about as long as the shortest wait, so it is done meanwhile.
  public func waitForSettle(quietMs: Int, timeoutMs: Int) async throws -> Double {
    async let looked: Void = lookAtProcess()
    let ms = try await settle(quietMs: quietMs, timeoutMs: timeoutMs)
    await looked
    return ms
  }

  private func settle(quietMs: Int, timeoutMs: Int) async throws -> Double {
    let t0 = Clock.monoMs()
    if companion != nil, let elapsed = await companionSettle(quietMs: quietMs, timeoutMs: timeoutMs) { return elapsed }
    var reference: [UInt8]?, quietSince = t0
    while true {
      let fp = Pixels.fingerprint(try await capturePNG().image), now = Clock.monoMs()
      if let r = reference, !Pixels.changed(r, fp) {
        if now - quietSince >= Double(quietMs) { return now - t0 }
      } else { reference = fp; quietSince = now }
      if now - t0 >= Double(timeoutMs) { return now - t0 }
    }
  }

  /// Settled = the companion has seen no window or content event for `quietMs` and two reads of the tree 60 ms apart are
  /// identical (an animation moves bounds without events). nil when the companion stops answering: the caller uses pixels.
  private func companionSettle(quietMs: Int, timeoutMs: Int) async -> Double? {
    let t0 = Clock.monoMs()
    var polls = 0
    while true {
      guard let e = await ask(["op": "events"]), e["ok"] as? Bool == true, let quiet = e["quietMs"] as? Double ?? (e["quietMs"] as? Int).map(Double.init) else { return nil }
      let waited = Clock.monoMs() - t0
      if quiet >= Double(quietMs), waited >= Double(quietMs) {
        guard let a = await ask(["op": "tree"]) else { return nil }
        try? await Task.sleep(nanoseconds: 60_000_000)
        guard let b = await ask(["op": "tree"]) else { return nil }
        if (a["windows"] as? NSArray)?.isEqual(b["windows"] as? NSArray) == true { return Clock.monoMs() - t0 }
      }
      if waited >= Double(timeoutMs) { return waited }
      polls += 1
      try? await Task.sleep(nanoseconds: 25_000_000)
    }
  }

  // MARK: Node actions (companion)

  /// Clicks the node of `e` with ACTION_CLICK. nil when that is not possible and the caller should tap the coordinates.
  private func nodeClick(_ e: UIElement, retry: Bool = true) async -> ActionOutcome? {
    guard companion != nil, let t = last?.targets[e.ref] else { return nil }
    let t0 = Clock.monoMs()
    guard let r = await ask(["op": "click", "path": t.path, "b": t.bounds, "c": t.cls]) else { return nil }
    if r["ok"] as? Bool == true { return ActionOutcome(ok: true, channel: "a11y-click", injectMs: Clock.monoMs() - t0) }
    // "stale": the screen moved on since the tree this ref comes from. Read it again and find the same element once.
    guard retry, r["err"] as? String == "stale", let fresh = await companionCapture(since: Clock.monoMs()),
          let again = try? rematch(e, in: fresh.tree) else { return nil }
    return await nodeClick(again, retry: false)
  }

  /// ACTION_SET_TEXT, then the node's own text as read back by the companion. nil: not handled, use adb typing.
  private func nodeType(_ text: String, _ field: UIElement) async -> String?? {
    guard companion != nil, let t = last?.targets[field.ref] else { return nil }
    guard let r = await ask(["op": "setText", "path": t.path, "b": t.bounds, "c": t.cls, "text": text]), r["ok"] as? Bool == true else { return nil }
    let secure = field.role == "secureTextField"
    let got = r["text"] as? String ?? "", length = r["length"] as? Int ?? got.count
    if secure ? length == text.count : got == text { return .some(nil) }
    return nil
  }

  // MARK: Actions

  public func perform(_ action: DeviceAction, in tree: UITree?) async throws -> ActionOutcome {
    let t0 = Clock.monoMs()
    var error: String?, channel = "adb-input"
    if case .wait(let ms) = action {
      try await Task.sleep(nanoseconds: UInt64(max(0, ms)) * 1_000_000)
      return ActionOutcome(ok: true, channel: "wait", injectMs: 0)
    }
    switch action {
    case .tapElement(let ref):
      let found = try resolve(ref, tree)
      if let done = await nodeClick(found) { return done }
      let e = try await uncovered(found)
      try await act("input tap \(px(Point(x: e.frame.midX, y: e.frame.midY)))")
    case .longPress(let ref):
      let e = try await uncovered(resolve(ref, tree)), at = px(Point(x: e.frame.midX, y: e.frame.midY))
      try await act("input swipe \(at) \(at) 900")
    case .swipeRow(let ref, let direction):
      let e = try await uncovered(resolve(ref, tree)), w = last?.tree.screenSize.x ?? screenPx.x / density
      let ends = [Point(x: w * 0.88, y: e.frame.midY), Point(x: w * 0.12, y: e.frame.midY)]
      let (a, b) = direction == "right" ? (ends[1], ends[0]) : (ends[0], ends[1])
      try await act("input swipe \(px(a)) \(px(b)) 300")
    case .tapPoint(let p): try await act("input tap \(px(p))")
    case .typeText(let ref, let text): error = try await type(text, ref, tree, channel: &channel)
    case .clearText(let ref): error = try await type("", ref, tree, channel: &channel)
    case .swipe(let a, let b, let ms): try await act("input swipe \(px(a)) \(px(b)) \(max(1, ms))")
    case .scroll(let direction):
      guard try await scroll(direction.lowercased()) else {
        return ActionOutcome(ok: false, channel: "none", injectMs: 0, error: "unknown scroll direction \(direction)")
      }
    case .pressKey(let key):
      if key.lowercased() == "back", let r = await ask(["op": "back"]), r["ok"] as? Bool == true {
        return ActionOutcome(ok: true, channel: "a11y-back", injectMs: Clock.monoMs() - t0)
      }
      guard let code = ["return": 66, "enter": 66, "back": 4, "home": 3][key.lowercased()] else {
        return ActionOutcome(ok: false, channel: "none", injectMs: 0, error: "unknown key \(key)")
      }
      try await act("input keyevent \(code)")
    case .wait: break
    }
    return ActionOutcome(ok: error == nil, channel: channel, injectMs: Clock.monoMs() - t0, error: error)
  }

  /// Every input makes the stored dump stale, also when the command fails half-way.
  private func act(_ script: String) async throws {
    last?.screenHash = nil
    try await inject(script)
  }

  /// Scrolls by about half a page; "down" reveals what is below. A carousel or map under the finger can swallow the drag,
  /// so when nothing moved it is tried once more from another place. At the end of the content neither try moves anything.
  private func scroll(_ direction: String) async throws -> Bool {
    // start and end as fractions of the screen
    let tries: [(Point, Point)]
    func p(_ x: Double, _ y: Double) -> Point { Point(x: x, y: y) }
    switch direction {
    case "down": tries = [(p(0.5, 0.72), p(0.5, 0.28)), (p(0.5, 0.42), p(0.5, 0.12))]
    case "up": tries = [(p(0.5, 0.28), p(0.5, 0.72)), (p(0.5, 0.58), p(0.5, 0.86))]
    case "left": tries = [(p(0.15, 0.5), p(0.85, 0.5)), (p(0.15, 0.7), p(0.85, 0.7))]
    case "right": tries = [(p(0.85, 0.5), p(0.15, 0.5)), (p(0.85, 0.7), p(0.15, 0.7))]
    default: return false
    }
    let s = last?.tree.screenSize ?? Point(x: screenPx.x / density, y: screenPx.y / density)
    let before = try await shell(Self.hash).text
    for (a, b) in tries {
      try await act("input swipe \(px(p(a.x * s.x, a.y * s.y))) \(px(p(b.x * s.x, b.y * s.y))) 300")
      _ = try await waitForSettle(quietMs: 100, timeoutMs: 1_500)
      if try await shell(Self.hash).text != before { break }
    }
    return true
  }

  private func resolve(_ ref: String, _ tree: UITree?) throws -> UIElement {
    guard let want = (tree ?? last?.tree)?.element(ref) else { throw UnderstudyError("ref.unknown", "no element @\(ref) in the last snapshot") }
    guard let tree, let now = last?.tree, tree.capturedAtMs != now.capturedAtMs else { return want }
    return try rematch(want, in: now)
  }

  /// The same element in a newer tree, by identity, nearest first.
  private func rematch(_ want: UIElement, in now: UITree) throws -> UIElement {
    let same = now.elements.filter { e in
      if let id = want.identifier { return e.identifier == id }
      return e.role == want.role && e.label == want.label
    }
    func distance(_ e: UIElement) -> Double { abs(e.frame.midX - want.frame.midX) + abs(e.frame.midY - want.frame.midY) }
    guard let e = same.min(by: { distance($0) < distance($1) }) else {
      throw UnderstudyError("ref.stale", "@\(want.ref) \(want.role) \"\(want.label ?? want.identifier ?? "")\" is no longer on screen")
    }
    return e
  }

  /// uiautomator lists app elements that the on-screen keyboard hides; a tap there would press a key instead.
  private func uncovered(_ e: UIElement) async throws -> UIElement {
    guard try await keyboardTop().map({ e.frame.midY * density >= $0 }) ?? false else { return e }
    try await act("input keyevent 111")  // Escape closes the keyboard and, unlike Back, never leaves the screen
    let end = Clock.monoMs() + 2_000
    while try await keyboardTop() != nil {
      guard Clock.monoMs() < end else { throw UnderstudyError("android.keyboard", "the on-screen keyboard covers the element and did not close") }
    }
    return try rematch(e, in: await dump(since: Clock.monoMs()).tree)  // the layout moved
  }

  /// Top edge of the visible keyboard in pixels, nil when there is none.
  private func keyboardTop() async throws -> Double? {
    let out = try await shell("dumpsys window InputMethod").text
    guard out.contains("isVisible=true"), let region = out.range(of: "touchable region=SkRegion("),
          let end = out[region.upperBound...].firstIndex(of: "\n") else { return nil }
    // "((0,1517,1080,2424))", one (left,top,right,bottom) per rectangle
    let n = out[region.upperBound..<end].split(whereSeparator: { !$0.isNumber }).compactMap { Double($0) }
    return stride(from: 1, to: n.count, by: 4).map { n[$0] }.min()
  }

  // MARK: Text

  /// Replaces the content of the field and reads it back. Returns an error text, or nil when the field holds `text`.
  private func type(_ text: String, _ ref: String?, _ tree: UITree?, channel: inout String) async throws -> String? {
    guard text.unicodeScalars.allSatisfy({ (32...126).contains($0.value) || $0 == "\n" }) else {
      return "adb can only type ASCII text"
    }
    let field: UIElement, focusTap: String
    if companion != nil {
      // The node is addressed in the newest companion tree; a missing ref means the field in focus.
      var target: UIElement?
      if let ref { target = try? resolve(ref, tree) }
      if target == nil || last?.targets[target!.ref] == nil, let c = await companionCapture(since: Clock.monoMs()) {
        if let ref, let old = (tree ?? nil)?.element(ref) { target = try? rematch(old, in: c.tree) }
        else if ref == nil, let r = c.focusedRef { target = c.tree.element(r) }
      }
      if let f = target, f.role == "textField" || f.role == "secureTextField", let done = await nodeType(text, f) { channel = "a11y-set-text"; return done }
    }
    if let ref {
      field = try await uncovered(resolve(ref, tree))
      focusTap = "input tap \(px(Point(x: field.frame.midX, y: field.frame.midY)))\n"
    } else {
      let now = try await dump(since: Clock.monoMs())
      guard let r = now.focusedRef, let e = now.tree.element(r), e.role == "textField" || e.role == "secureTextField" else {
        throw UnderstudyError("type.noFocus", "no focused text field; pass the field to type into")
      }
      field = e; focusTap = ""
    }
    // `input text` turns "%s" into a space, so such a pair is sent in two parts.
    let lines = text.components(separatedBy: "\n").map { line in
      line.replacingOccurrences(of: "%s", with: "%\u{0}s").components(separatedBy: "\u{0}").filter { !$0.isEmpty }
        .map { "input text \(Self.quoted($0))" }.joined(separator: "\n")
    }
    let clear = focusTap + "input keycombination 113 29\ninput keyevent 67\n"  // Ctrl+A, Delete
    let enter = lines.joined(separator: "\ninput keyevent 66\n")
    let secure = field.role == "secureTextField"
    var got = ""
    for _ in 0..<2 {
      if secure {
        // A mask of the right length could be the previous password. Prove the focused field was empty first.
        try await act(clear)
        let cleared = try await dump(since: Clock.monoMs())
        guard let e = try? rematch(field, in: cleared.tree), e.ref == cleared.focusedRef,
              (e.value ?? "").isEmpty else { return "could not verify that the secure field was cleared" }
        if text.isEmpty { return nil }
        try await act(enter)
      } else {
        // Delete in an empty field is not harmless: some editors answer it by moving to the field before.
        let held = (try? rematch(field, in: try await dump(since: Clock.monoMs()).tree))?.value ?? field.value ?? ""
        try await act((held.isEmpty ? focusTap : clear) + enter)
      }
      let now = try await dump(since: Clock.monoMs())
      guard let e = try? rematch(field, in: now.tree) else { return "the field left the screen while typing" }
      got = e.value ?? ""
      if Self.matchesReadback(got, expected: text, secureAfterClear: secure) { return nil }
    }
    return "the field did not take the text (it holds \(got.count) characters, expected \(text.count))"
  }

  static func matchesReadback(_ value: String, expected: String, secureAfterClear: Bool) -> Bool {
    value == expected || (secureAfterClear && value.count == expected.count && value.allSatisfy { "•●*".contains($0) })
  }

  // MARK: Lifecycle

  /// `arguments` are passed to `am start` (for example `--es key value`). A reset clears the app's data and permissions.
  public func launch(appId: String, resetState: Bool, arguments: [String]) async throws {
    try await launch(appId: appId, resetState: resetState, arguments: arguments, environment: [:])
  }

  /// Android apps have no environment of their own: each variable becomes a string extra (`--es name value`), best effort.
  public func launch(appId: String, resetState: Bool, arguments: [String], environment: [String: String]) async throws {
    let arguments = arguments + environment.keys.sorted().flatMap { ["--es", $0, environment[$0]!] }
    last = nil
    let app = Self.quoted(appId)
    if let apkPath, try await shell("pm path \(app)").text.isEmpty {
      try await Shell.check([adb, "-s", info.id, "install", "-r", apkPath], timeout: 300)
    }
    let activity = try await shell("cmd package resolve-activity --brief -c android.intent.category.LAUNCHER \(app)").text
      .split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
    guard activity.contains("/") else { throw UnderstudyError("app.notInstalled", "\(appId) is not installed on \(info.name)") }
    _ = try await shell("am force-stop \(app)")
    if resetState {
      // Android's own one-time tip over full-screen apps ("Viewing full screen") comes once per device, so a test that
      // meets it cannot be repeated. Only on an emulator: a phone's settings are its owner's.
      if info.id.hasPrefix("emulator-") { _ = try? await shell("settings put secure immersive_mode_confirmations confirmed") }
      let r = try await shell("pm clear \(app)").text
      guard r.contains("Success") else { throw UnderstudyError("app.reset", "could not clear the data of \(appId): \(r.prefix(200))") }
    }
    let facts = try await shell("date '+%m-%d %H:%M:%S.%N'; cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME").text
      .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    launched = Launch(app: appId, since: AndroidProcess.time(facts.first ?? ""), home: facts.last.flatMap { $0.contains("/") ? $0.components(separatedBy: "/").first : nil })
    let started = try await shell((["am start -W -n", Self.quoted(activity)] + arguments.map(Self.quoted)).joined(separator: " ") + " 2>&1", timeout: 60).text
    guard !started.contains("Error") else { throw UnderstudyError("app.launch", started.prefix(300).description) }
    // React Native draws an empty window first; the app is ready once something readable is in it.
    let t0 = Clock.monoMs()
    while Clock.monoMs() - t0 < 30_000 {
      let read = try? await dump(since: Clock.monoMs())
      if let c = read, await absence(c.packages) == .notRunning { throw UnderstudyError(UnderstudyError.appStopped, "the app stopped while it was starting (\(appId))") }
      guard let t = read?.tree, t.elements.contains(where: { $0.label != nil }) else { continue }
      // A system prompt (permission, crash) may hold the focus instead: after a while the caller has to see it.
      if Clock.monoMs() - t0 > 10_000 { return }
      if try await shell("dumpsys window displays | grep mCurrentFocus").text.contains(appId + "/") { return }
    }
    throw UnderstudyError("app.notReady", "\(appId) launched but showed no readable elements within 30 s")
  }

  /// A deep link or web URL as a VIEW intent.
  public func openURL(_ url: String) async throws {
    last = nil
    let r = try await shell("am start -W -a android.intent.action.VIEW -d \(Self.quoted(url)) 2>&1", timeout: 30).text
    guard !r.contains("Error") else { throw UnderstudyError("device.openURL", r.prefix(300).description) }
  }

  public func terminate(appId: String) async throws {
    last = nil
    _ = try await shell("am force-stop \(Self.quoted(appId))")
  }
}
