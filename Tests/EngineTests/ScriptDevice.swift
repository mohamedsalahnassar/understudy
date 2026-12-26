// Fakes for the tests of the agent's session: an app written as screens, and test pictures.
import CoreGraphics
import Foundation
import ImageIO
import UnderstudyCore
import UniformTypeIdentifiers
@testable import Engine

/// A fake app written as screens of elements and a function from a tap to the next screen.
final class ScriptDevice: DeviceDriver, @unchecked Sendable {
  struct State { var screen = "start"; var fields: [String: String] = [:]; var alert: String?; var page = 0 }
  typealias Layout = @Sendable (State) -> [UIElement]
  typealias Handler = @Sendable (inout State, String) -> Void
  let info = DeviceInfo(id: "script", name: "Script device", platform: .ios, osVersion: "0", state: "booted")
  private let lock = NSLock()
  private var state = State()
  private var _taps: [String] = [], _typed: [String] = [], _gestures: [String] = [], _actions: [String] = []
  private let layout: Layout, handle: Handler

  init(layout: @escaping Layout, handle: @escaping Handler) { self.layout = layout; self.handle = handle }
  /// What the system calls the app in its prompts.
  var displayName: String?
  func appName(_ appId: String) async -> String? { displayName }
  var taps: [String] { lock.withLock { _taps } }
  var typed: [String] { lock.withLock { _typed } }
  var gestures: [String] { lock.withLock { _gestures } }
  var all: [String] { lock.withLock { _actions } }

  static func el(_ role: String, _ label: String?, _ id: String? = nil, x: Double = 20, y: Double, w: Double = 200, h: Double = 40, value: String? = nil) -> UIElement {
    UIElement(ref: "?", role: role, label: label, identifier: id, value: value, frame: Rect(x: x, y: y, width: w, height: h))
  }

  func launch(appId: String, resetState: Bool, arguments: [String]) async throws { lock.withLock { state = State() } }
  func terminate(appId: String) async throws {}
  func waitForSettle(quietMs: Int, timeoutMs: Int) async throws -> Double { 0 }
  func screenshot() async throws -> Screenshot { Screenshot(png: Data([1]), pixelWidth: 1, pixelHeight: 1, scale: 1, captureMs: 0) }
  func snapshot() async throws -> UITree { lock.withLock { tree() } }

  private func tree() -> UITree {
    var els = layout(state)
    if let a = state.alert {
      els = [Self.el("text", a, y: 400), Self.el("button", "OK", y: 450, w: 80)]
    }
    for i in els.indices {
      els[i].ref = "e\(i + 1)"
      if ["textField", "secureTextField"].contains(els[i].role), let id = els[i].identifier, let v = state.fields[id] { els[i].value = v }
    }
    return UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: els, capturedAtMs: Clock.nowMs(), captureMs: 0)
  }

  func perform(_ action: DeviceAction, in seen: UITree?) async throws -> ActionOutcome {
    lock.withLock {
      let now = tree()
      func live(_ ref: String) -> UIElement? {
        guard let s = seen?.element(ref) else { return nil }
        return now.elements.first { $0.role == s.role && $0.label == s.label && $0.identifier == s.identifier }
      }
      switch action {
      case let .tapElement(ref):
        guard let e = live(ref) else { return ActionOutcome(ok: false, channel: "script", injectMs: 0, error: "stale") }
        _taps.append(e.label ?? ""); _actions.append("tap " + (e.label ?? ""))
        if state.alert != nil, e.label == "OK" { state.alert = nil } else { handle(&state, e.label ?? "") }
      case let .typeText(ref, text):
        guard let ref, let id = live(ref)?.identifier else { return ActionOutcome(ok: false, channel: "script", injectMs: 0, error: "no field") }
        state.fields[id] = text; _typed.append(text); _actions.append("type " + text)
      case let .longPress(ref), let .swipeRow(ref, _):
        guard let e = live(ref) else { return ActionOutcome(ok: false, channel: "script", injectMs: 0, error: "stale") }
        var what = "hold "; if case let .swipeRow(_, d) = action { what = "swipe \(d) " }
        _actions.append(what + (e.label ?? "")); handle(&state, what + (e.label ?? ""))
      case .swipe: _gestures.append("swipe"); _actions.append("swipe"); handle(&state, "swipe")
      case .scroll: _gestures.append("scroll"); _actions.append("scroll"); handle(&state, "scroll")
      case let .pressKey(k): _actions.append("key " + k); handle(&state, "key " + k)
      default: break
      }
      return ActionOutcome(ok: true, channel: "script", injectMs: 0)
    }
  }
}

enum TestPicture {
  static func white(_ w: Int, _ h: Int) -> Data {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    c.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let out = NSMutableData()
    let d = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(d, c.makeImage()!, nil)
    CGImageDestinationFinalize(d)
    return out as Data
  }

  /// The red channel at a point from the top left.
  static func red(_ png: Data, x: Int, y: Int) -> UInt8 {
    let image = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(png as CFData, nil)!, 0, nil)!
    var pixel = [UInt8](repeating: 0, count: 4)
    let c = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    c.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
    return pixel[0]
  }
}
