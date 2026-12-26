// A pretend device: the WebdriverIO demo app's Home tab and login/sign-up forms as a small state machine.
// For engine tests, UI work and demos without a simulator (set <PREFIX>FAKE_DEVICE=1). It is never picked implicitly,
// and every result it produces names it "Simulated device".
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UnderstudyCore

public final class SimulatedDevice: DeviceDriver, @unchecked Sendable {
  public static let deviceInfo = DeviceInfo(id: "simulated", name: "Simulated device", platform: .ios, osVersion: "0", state: "booted")
  enum Tab: String, CaseIterable { case home = "Home", webview = "Webview", login = "Login", forms = "Forms" }
  public struct Options: Sendable {
    /// Snapshots the success alert needs before it shows up, like a real animation.
    public var alertDelaySnapshots = 0
    /// Breaks the next N taps (nothing happens, the driver reports an error).
    public var failingTaps = 0
    /// Renames the login button's identifier, as an app update would.
    public var loginButtonId = "button-LOGIN"
    public init() {}
  }

  private let lock = NSLock()
  private var o: Options
  private var running = false, tab = Tab.home, signUp = false, email = "", password = "", confirm = ""
  private var focused: String?, alert: (title: String, body: String)?, alertIn = 0, errorText: String?
  private var _log: [DeviceAction] = [], _launches = 0, _resets = 0

  public init(options: Options = Options()) { o = options }
  public var info: DeviceInfo { Self.deviceInfo }
  public var performed: [DeviceAction] { lock.withLock { _log } }
  public var launches: Int { lock.withLock { _launches } }
  public var resets: Int { lock.withLock { _resets } }

  public var openedURLs: [String] { lock.withLock { _urls } }
  public var launchArguments: [[String]] { lock.withLock { _args } }
  public var launchEnvironments: [[String: String]] { lock.withLock { _envs } }
  private var _urls: [String] = [], _args: [[String]] = [], _envs: [[String: String]] = []

  public func openURL(_ url: String) async throws { lock.withLock { _urls.append(url); running = true } }

  public func launch(appId: String, resetState: Bool, arguments: [String], environment: [String: String]) async throws {
    lock.withLock { _envs.append(environment) }
    try await launch(appId: appId, resetState: resetState, arguments: arguments)
  }

  public func launch(appId: String, resetState: Bool, arguments: [String]) async throws {
    lock.withLock {
      _args.append(arguments)
      running = true; tab = .home; signUp = false; email = ""; password = ""; confirm = ""
      focused = nil; alert = nil; errorText = nil; _launches += 1
      if resetState { _resets += 1 }
    }
  }
  public func terminate(appId: String) async throws { lock.withLock { running = false } }
  public func waitForSettle(quietMs: Int, timeoutMs: Int) async throws -> Double { 1 }

  public func snapshot() async throws -> UITree {
    lock.withLock {
      if alertIn > 0 { alertIn -= 1 }
      return tree()
    }
  }

  private func tree() -> UITree {
    var e: [UIElement] = []
    func add(_ role: String, _ label: String?, id: String? = nil, value: String? = nil, _ x: Double, _ y: Double, _ w: Double, _ h: Double) {
      e.append(UIElement(ref: "e\(e.count + 1)", role: role, label: label, identifier: id, value: value, frame: Rect(x: x, y: y, width: w, height: h)))
    }
    if running, let a = alert, alertIn == 0 {
      add("text", a.title, 80, 360, 240, 24); add("text", a.body, 80, 390, 240, 20); add("button", "OK", 80, 430, 240, 44)
    } else if running {
      switch tab {
      case .login:
        add("text", "Login / Sign up Form", id: "Login-screen", 20, 70, 360, 40)
        add("button", "Login", id: "button-login-container", 60, 130, 120, 44)
        add("button", "Sign up", id: "button-sign-up-container", 220, 130, 120, 44)
        add("textField", "Email", id: "input-email", value: email, 40, 200, 320, 44)
        add("secureTextField", "Password", id: "input-password", value: String(repeating: "•", count: password.count), 40, 260, 320, 44)
        if signUp {
          add("secureTextField", "Confirm password", id: "input-repeat-password", value: String(repeating: "•", count: confirm.count), 40, 320, 320, 44)
        }
        if let t = errorText { add("text", t, 40, 375, 320, 20) }
        if signUp { add("button", "SIGN UP", id: "button-SIGN UP", 60, 410, 280, 50) } else { add("button", "LOGIN", id: o.loginButtonId, 60, 410, 280, 50) }
      case .home: add("text", "WEBDRIVER", id: "Home-screen", 80, 300, 240, 40); add("text", "Demo app for the appium-boilerplate", 40, 350, 320, 20)
      default: add("text", tab.rawValue, id: "\(tab.rawValue)-screen", 20, 70, 360, 40)
      }
      for (i, t) in Tab.allCases.enumerated() { add("tab", t.rawValue, Double(i) * 100, 790, 100, 60) }
    }
    return UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: e, capturedAtMs: Clock.nowMs(), captureMs: 0)
  }

  public func perform(_ action: DeviceAction, in seen: UITree?) async throws -> ActionOutcome {
    lock.withLock {
      _log.append(action)
      func fail(_ m: String) -> ActionOutcome { ActionOutcome(ok: false, channel: "simulated", injectMs: 0, error: m) }
      let now = tree()
      // Refs belong to the snapshot they came from, exactly like on a real device.
      func current(_ ref: String) -> UIElement? {
        guard let s = seen?.element(ref) else { return nil }
        return now.elements.first { $0.role == s.role && $0.identifier == s.identifier && $0.label == s.label && $0.frame == s.frame }
      }
      switch action {
      case let .tapElement(ref):
        guard let e = current(ref) else { return fail("stale element \(ref)") }
        if o.failingTaps > 0 { o.failingTaps -= 1; return fail("simulated injection failure") }
        tap(e)
      case let .tapPoint(p):
        guard let e = now.elements.last(where: { $0.frame.contains(p) }) else { break }
        tap(e)
      case let .typeText(ref, text):
        if let ref { guard let e = current(ref) else { return fail("stale element \(ref)") }; focused = e.identifier }
        switch focused {
        case "input-email": email = text
        case "input-password": password = text
        case "input-repeat-password": confirm = text
        default: return fail("nothing focused")
        }
      case let .clearText(ref):
        guard let e = current(ref) else { return fail("stale element \(ref)") }
        if e.identifier == "input-email" { email = "" } else if e.identifier == "input-password" { password = "" } else { confirm = "" }
      case .longPress, .swipeRow, .swipe, .scroll, .pressKey, .wait: break
      }
      return ActionOutcome(ok: true, channel: "simulated", injectMs: 1)
    }
  }

  private func tap(_ e: UIElement) {
    if alert != nil { if e.label == "OK" { alert = nil }; return }
    if e.role == "tab", let t = Tab(rawValue: e.label ?? "") { tab = t; return }
    switch e.identifier {
    case "button-login-container": signUp = false
    case "button-sign-up-container": signUp = true
    case "input-email", "input-password", "input-repeat-password": focused = e.identifier
    case "button-SIGN UP", o.loginButtonId:
      errorText = !email.contains("@") ? "Please enter a valid email address"
        : password.count < 8 ? "Please enter at least 8 characters"
        : signUp && confirm != password ? "Please enter the same password" : nil
      guard errorText == nil else { return }
      alert = signUp ? ("Signed Up!", "You successfully signed up!") : ("Success", "You are logged in!")
      alertIn = o.alertDelaySnapshots + 1
    default: break
    }
  }

  public func screenshot() async throws -> Screenshot {
    let t = lock.withLock { tree() }
    let w = Int(t.screenSize.x), h = Int(t.screenSize.y)
    guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw UnderstudyError("image", "no bitmap context") }
    c.setFillColor(gray: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    for e in t.elements {
      let r = CGRect(x: e.frame.x, y: Double(h) - e.frame.y - e.frame.height, width: e.frame.width, height: e.frame.height)
      if e.role != "text" { c.setStrokeColor(gray: 0.6, alpha: 1); c.stroke(r.insetBy(dx: 2, dy: 2)) }
      let shown = e.value.flatMap { $0.isEmpty ? nil : $0 } ?? e.label ?? ""
      let attr = [kCTFontAttributeName: CTFontCreateUIFontForLanguage(.system, 14, nil)!] as CFDictionary
      c.textPosition = CGPoint(x: r.minX + 10, y: r.midY - 5)
      CTLineDraw(CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, shown as CFString, attr)), c)
    }
    let out = NSMutableData()
    guard let img = c.makeImage(), let d = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else {
      throw UnderstudyError("image", "cannot encode PNG")
    }
    CGImageDestinationAddImage(d, img, nil); CGImageDestinationFinalize(d)
    return Screenshot(png: out as Data, pixelWidth: w, pixelHeight: h, scale: 1, captureMs: 0)
  }
}

public struct SimulatedDeviceProvider: DeviceProvider {
  public init() {}
  public func listDevices() async throws -> [DeviceInfo] { [SimulatedDevice.deviceInfo] }
  public func driver(for deviceId: String) async throws -> DeviceDriver { SimulatedDevice() }
}
