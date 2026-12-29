// The iOS test helper: one UI test that stays alive on the simulator. It answers on loopback what XCTest sees on the screen,
// and does the touches and the typing. One JSON line in, one JSON line out, one connection per request.
// Nothing leaves 127.0.0.1.
//
// Environment (set as TEST_RUNNER_* on `xcodebuild`): READER_PORT, READER_TOKEN, READER_PARENT (pid to outlive by nothing),
// READER_IDLE_S (quit after that long without a request).
import Darwin
import XCTest

/// Text as one event to whatever has the focus. `typeText` first looks for a focused element and finds none while iOS
/// offers a password of its own. XCTest has no public call for this; when Apple changes it, the public one is used.
enum TextEvent {
  static func type(_ text: String) -> Bool {
    guard let pathClass = NSClassFromString("XCPointerEventPath"), let recordClass = NSClassFromString("XCSynthesizedEventRecord") else { return false }
    func method(_ c: AnyClass, _ name: String) -> IMP? { class_getInstanceMethod(c, NSSelectorFromString(name)).map(method_getImplementation) }
    func make(_ c: AnyClass) -> AnyObject? { (c as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() }
    guard let initPath = method(pathClass, "initForTextInput"), let addText = method(pathClass, "typeText:atOffset:typingSpeed:shouldRedact:"),
          let initRecord = method(recordClass, "initWithName:"), let add = method(recordClass, "addPointerEventPath:"),
          let send = method(recordClass, "synthesizeWithError:"), let rawPath = make(pathClass), let rawRecord = make(recordClass) else { return false }
    typealias Init = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    typealias InitName = @convention(c) (AnyObject, Selector, NSString) -> Unmanaged<AnyObject>?
    typealias AddText = @convention(c) (AnyObject, Selector, NSString, Double, UInt64, ObjCBool) -> Void
    typealias Add = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    typealias Send = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> ObjCBool
    guard let path = unsafeBitCast(initPath, to: Init.self)(rawPath, NSSelectorFromString("initForTextInput"))?.takeUnretainedValue(),
          let record = unsafeBitCast(initRecord, to: InitName.self)(rawRecord, NSSelectorFromString("initWithName:"), "type")?.takeUnretainedValue() else { return false }
    unsafeBitCast(addText, to: AddText.self)(path, NSSelectorFromString("typeText:atOffset:typingSpeed:shouldRedact:"), text as NSString, 0, 60, true)
    unsafeBitCast(add, to: Add.self)(record, NSSelectorFromString("addPointerEventPath:"), path)
    var error: NSError?
    return unsafeBitCast(send, to: Send.self)(record, NSSelectorFromString("synthesizeWithError:"), &error).boolValue
  }
}

/// Setting a field's text and pressing an element through accessibility: no keyboard, no place on the screen. XCTest does
/// this itself but has no public call for it, so every step is checked first, and nil handles or an error text mean: do it
/// with a touch or with keys.
enum Direct {
  private static let interface: NSObject? = {
    let get = NSSelectorFromString("accessibilityInterface")
    guard XCUIDevice.shared.responds(to: get) else { return nil }
    return XCUIDevice.shared.perform(get)?.takeUnretainedValue() as? NSObject
  }()

  static func element(_ e: XCUIElementSnapshot) -> AnyObject? {
    let get = NSSelectorFromString("accessibilityElement")
    guard let e = e as? NSObject, e.responds(to: get) else { return nil }
    return e.perform(get)?.takeUnretainedValue()
  }

  /// "UITextField" or "UITextView": a SwiftUI field of several lines has the element type of one with a single line.
  static func className(_ e: XCUIElementSnapshot) -> String? {
    guard let e = e as? NSObject, e.responds(to: NSSelectorFromString("additionalAttributes")),
          let all = e.value(forKey: "additionalAttributes") as? [AnyHashable: Any] else { return nil }
    return all[5004 as NSNumber].map { "\($0)" }
  }

  private static func call(_ name: String, _ a: AnyObject, _ b: AnyObject?, _ c: AnyObject?) -> String? {
    let sel = NSSelectorFromString(name)
    guard let interface, let m = class_getInstanceMethod(type(of: interface), sel), method_getTypeEncoding(m).map({ String(cString: $0) }) == "B48@0:8@16@24@32^@40"
    else { return "not in this Xcode" }
    typealias Call = @convention(c) (AnyObject, Selector, AnyObject, AnyObject?, AnyObject?, UnsafeMutablePointer<NSError?>?) -> ObjCBool
    var error: NSError?
    let ok = unsafeBitCast(method_getImplementation(m), to: Call.self)(interface, sel, a, b, c, &error).boolValue
    return ok ? nil : error?.localizedDescription ?? "refused"
  }

  static func set(_ text: String, on element: AnyObject) -> String? {
    call("setAttribute:value:element:outError:", "XC_kAXXCAttributeValue" as NSString, text as NSString, element)
  }

  static func press(_ element: AnyObject) -> String? {
    let make = NSSelectorFromString("initWithAXAction:")
    guard let c = NSClassFromString("XCUIAccessibilityAction"), let m = class_getInstanceMethod(c, make), method_getTypeEncoding(m).map({ String(cString: $0) }) == "@20@0:8i16",
          let raw = (c as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue() else { return "not in this Xcode" }
    typealias Make = @convention(c) (AnyObject, Selector, Int32) -> Unmanaged<AnyObject>?
    guard let action = unsafeBitCast(method_getImplementation(m), to: Make.self)(raw, make, 2010)?.takeUnretainedValue() else { return "no action" }
    return call("performAction:onElement:value:error:", action, element, nil)
  }
}

final class ReaderTests: XCTestCase {
  private var quit = false
  /// The accessibility elements of the last "tree", in its order, and which read that was.
  private var handles: [AnyObject?] = [], reads = 0

  func testServe() throws {
    continueAfterFailure = true
    let env = ProcessInfo.processInfo.environment
    guard let port = env["READER_PORT"].flatMap(UInt16.init), let token = env["READER_TOKEN"], !token.isEmpty else {
      throw XCTSkip("started without READER_PORT and READER_TOKEN")
    }
    let parent = env["READER_PARENT"].flatMap { pid_t($0) }
    let idle = env["READER_IDLE_S"].flatMap(Double.init) ?? 600

    let listener = socket(AF_INET, SOCK_STREAM, 0)
    var yes: Int32 = 1
    setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    XCTAssertEqual(bound, 0, "cannot listen on 127.0.0.1:\(port)")
    guard bound == 0, listen(listener, 8) == 0 else { return }
    defer { close(listener) }

    var last = Date()
    while !quit {
      var poll = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
      if Darwin.poll(&poll, 1, 200) > 0 {
        let connection = accept(listener, nil, nil)
        if connection >= 0 {
          serve(connection, token: token)
          close(connection)
          last = Date()
        }
      }
      if Date().timeIntervalSince(last) > idle { break }
      if let parent, kill(parent, 0) != 0, errno == ESRCH { break }
      RunLoop.current.run(until: Date().addingTimeInterval(0.001))
    }
  }

  private func serve(_ connection: Int32, token: String) {
    var one: Int32 = 1
    setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    var wait = timeval(tv_sec: 2, tv_usec: 0)
    setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while !data.contains(0x0A), data.count < 65_536 {
      let n = read(connection, &buffer, buffer.count)
      if n <= 0 { break }
      data.append(contentsOf: buffer[0..<n])
    }
    guard let request = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], request["token"] as? String == token else { return }
    let began = Date(), said = answer(request), took = Date().timeIntervalSince(began)
    if took > 2 { NSLog("READER slow %@ %.1f s", request["cmd"] as? String ?? "?", took) }
    var reply = (try? JSONSerialization.data(withJSONObject: said)) ?? Data(#"{"error":"not encodable"}"#.utf8)
    reply.append(0x0A)
    reply.withUnsafeBytes { raw in
      var sent = 0
      while sent < raw.count {
        let n = write(connection, raw.baseAddress!.advanced(by: sent), raw.count - sent)
        if n <= 0 { break }
        sent += n
      }
    }
  }

  private func answer(_ request: [String: Any]) -> [String: Any] {
    let command = request["cmd"] as? String
    if command == "quit" { quit = true; return ["ok": true] }
    if command == "ping" { return ["ok": true] }
    if command == "home" { XCUIDevice.shared.press(.home); return ["ok": true] }
    if command == "png" { return ["png": XCUIScreen.main.screenshot().pngRepresentation.base64EncodedString()] }
    if command == "print" {                         // 32×32 grey values: has the picture come to rest?
      var out = [UInt8](repeating: 0, count: 1024)
      guard let image = XCUIScreen.main.screenshot().image.cgImage else { return ["error": "no picture"] }
      out.withUnsafeMutableBytes { buf in
        guard let c = CGContext(data: buf.baseAddress, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
        c.interpolationQuality = .medium
        c.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
      }
      return ["print": Data(out).base64EncodedString()]
    }
    guard let bundle = request["bundle"] as? String else { return ["error": "no bundle"] }
    // Never `launch()`: that would restart the app under test.
    let app = XCUIApplication(bundleIdentifier: bundle)
    switch command {
    case "front":
      // Once, after the reader started: its own app may have come in front of the one under test.
      if app.state == .runningBackground || app.state == .runningBackgroundSuspended { app.activate() }
      return ["ok": true, "state": app.state.rawValue]
    case "hold", "drag":
      guard let x = request["x"] as? Double, let y = request["y"] as? Double, app.state == .runningForeground else {
        return ["error": "cannot touch"]
      }
      let origin = app.coordinate(withNormalizedOffset: .zero), from = origin.withOffset(CGVector(dx: x, dy: y))
      if command == "hold" { from.press(forDuration: 1.0); return ["ok": true] }
      guard let toX = request["toX"] as? Double else { return ["error": "no end"] }
      // Slow, and still at the end: what the row has under it shows, and nothing is flung.
      from.press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: toX, dy: y)), withVelocity: .slow, thenHoldForDuration: 0.3)
      return ["ok": true]
    case "type":
      // At the end of the field, so that deleting takes out what it held.
      guard let x = request["x"] as? Double, let y = request["y"] as? Double, let text = request["text"] as? String,
            app.state == .runningForeground else { return ["error": "cannot type"] }
      app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)).tap()
      let keyboard = app.keyboards.firstMatch
      // For a new password iOS offers one of its own in place of the keyboard. Another process draws that panel, so its
      // close button has no name here, only a place: the far upper corner (the near one where text runs right to left).
      let panel = app.otherElements["inputView"]
      let end = Date().addingTimeInterval(3)
      while !keyboard.exists, !(panel.exists && panel.frame.height > 300), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
      if !keyboard.exists, panel.exists {
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let f = panel.frame
        for x in [f.maxX - 32, f.minX + 32] where !keyboard.exists {
          app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: f.minY + 47)).tap()
          _ = keyboard.waitForExistence(timeout: 1.5)
        }
      }
      guard keyboard.exists else { return ["error": "no keyboard"] }
      // Keys sent while it slides in get lost.
      if request["steady"] as? Bool == true {
        var before = CGRect.null
        for _ in 0..<20 {
          let now = keyboard.frame
          if now == before { break }
          before = now
          RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
      }
      let keys = String(repeating: XCUIKeyboardKey.delete.rawValue, count: request["delete"] as? Int ?? 0) + text
      if request["steady"] as? Bool == true, TextEvent.type(keys) { return ["ok": true, "by": "event"] }
      app.typeText(keys)
      return ["ok": true]
    case "tree":
      do {
        // A permission prompt belongs to the home screen's process and lies over the app.
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if board.alerts.count > 0 { return tree(try board.alerts.firstMatch.snapshot(), front: "com.apple.springboard", app) }
        guard app.state == .runningForeground else {
          if board.state == .runningForeground { return tree(try board.snapshot(), front: "com.apple.springboard", app) }
          handles = []; reads += 1                  // another app: which one can't be asked, and nothing of it is read
          return ["nodes": [[String: Any]](), "front": "", "read": reads, "state": app.state.rawValue]
        }
        let root = try app.snapshot()
        // While an alert is open nothing behind it can be used, and the page behind is not what a person reads.
        return tree(alert(in: root) ?? root, front: bundle, app)
      } catch { return ["error": "\(error)"] }
    case "set", "act":
      // On an element of the last "tree", by its number there.
      guard request["read"] as? Int == reads, let n = request["n"] as? Int, handles.indices.contains(n), let element = handles[n] else { return ["error": "stale"] }
      let why = command == "set" ? Direct.set(request["text"] as? String ?? "", on: element) : Direct.press(element)
      return why.map { ["error": $0] } ?? ["ok": true]
    case "keys":
      guard let text = request["text"] as? String, app.keyboards.count > 0 else { return ["error": "no keyboard"] }
      app.typeText(text)
      return ["ok": true]
    case "touch":                                   // anywhere on the screen, whichever process draws there
      guard let x = request["x"] as? Double, let y = request["y"] as? Double else { return ["error": "cannot touch"] }
      let owner = request["front"] as? String ?? bundle
      XCUIApplication(bundleIdentifier: owner).coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)).tap()
      return ["ok": true]
    case "slide":
      guard let x = request["x"] as? Double, let y = request["y"] as? Double, let toX = request["toX"] as? Double, let toY = request["toY"] as? Double,
            let speed = request["speed"] as? Double, app.state == .runningForeground else { return ["error": "cannot slide"] }
      let zero = app.coordinate(withNormalizedOffset: .zero)
      zero.withOffset(CGVector(dx: x, dy: y)).press(forDuration: 0.02, thenDragTo: zero.withOffset(CGVector(dx: toX, dy: toY)),
                                                    withVelocity: XCUIGestureVelocity(CGFloat(speed)), thenHoldForDuration: request["rest"] as? Double ?? 0)
      return ["ok": true]
    default: return ["error": "unknown command"]
    }
  }

  private func alert(in e: XCUIElementSnapshot) -> XCUIElementSnapshot? {
    var found: XCUIElementSnapshot?
    func walk(_ e: XCUIElementSnapshot) {
      if e.elementType == .alert, e.frame.height > 0 { found = e; return }      // the last one lies on top
      e.children.forEach(walk)
    }
    walk(e)
    return found
  }

  /// Every element with its place among the others, and how the app under test is doing. The Mac side turns it into the tree
  /// that the tests work with.
  private func tree(_ root: XCUIElementSnapshot, front: String, _ app: XCUIApplication) -> [String: Any] {
    var nodes: [[String: Any]] = []
    var keyboard: Double?
    handles = []; reads += 1
    func walk(_ e: XCUIElementSnapshot, _ parent: Int) {
      if e.elementType == .statusBar { return }
      let f = e.frame
      if e.elementType == .keyboard || e.identifier == "SystemInputAssistantView" { if f.height > 0 { keyboard = min(keyboard ?? .infinity, f.minY) }; return }
      guard nodes.count < 1500 else { return }
      var n: [String: Any] = ["t": e.elementType.rawValue, "p": parent, "x": f.minX.isFinite ? f.minX : 0, "y": f.minY.isFinite ? f.minY : 0,
                              "w": f.width.isFinite ? f.width : 0, "h": f.height.isFinite ? f.height : 0]
      if !e.isEnabled { n["off"] = true }
      if e.isSelected { n["sel"] = true }
      if !e.label.isEmpty { n["l"] = e.label }
      if !e.identifier.isEmpty { n["i"] = e.identifier }
      if let hint = e.placeholderValue, !hint.isEmpty { n["hint"] = hint }
      if let v = e.value { let v = "\(v)"; if !v.isEmpty { n["v"] = v } }
      if e.elementType == .textField || e.elementType == .secureTextField || e.elementType == .searchField, let c = Direct.className(e) { n["c"] = c }
      nodes.append(n)
      handles.append(Direct.element(e))
      let me = nodes.count - 1
      e.children.forEach { walk($0, me) }
    }
    walk(root, -1)
    var reply: [String: Any] = ["nodes": nodes, "front": front, "read": reads, "state": app.state.rawValue]
    if let keyboard { reply["keyboard"] = keyboard }
    return reply
  }
}
