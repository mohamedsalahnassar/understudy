import Darwin
import Foundation
import Testing
import UnderstudyCore
@testable import DeviceKit

/// The companion's `tree` reply → the same UITree the uiautomator path builds, and the host side of the fallback.
@Suite struct AndroidCompanionTests {
  private func node(_ cls: String, _ b: [Int], t: String? = nil, d: String? = nil, r: String? = nil, h: String? = nil,
                    flags: [String] = [], k: [[String: Any]] = []) -> [String: Any] {
    var n: [String: Any] = ["c": cls, "b": b]
    if let t { n["t"] = t }; if let d { n["d"] = d }; if let r { n["r"] = r }; if let h { n["h"] = h }
    for f in flags { n[f] = true }
    if !k.isEmpty { n["k"] = k }
    return n
  }
  private func reply(_ windows: [[String: Any]], rotation: Int = 0) -> [String: Any] {
    ["ok": true, "rotation": rotation, "windows": windows.enumerated().map { ["w": $0.offset, "type": 1, "root": $0.element] as [String: Any] }]
  }
  private func tree(_ windows: [[String: Any]]) throws -> AndroidTree {
    try AndroidTree(companion: reply(windows), density: 2.5, screenPx: Point(x: 1000, y: 2000))
  }

  /// "Login" button around one text, an email field showing its hint, a password field holding a mask, a switch.
  private var login: [String: Any] {
    node("android.widget.FrameLayout", [0, 0, 1000, 2000], k: [
      node("android.widget.TextView", [50, 100, 500, 200], t: "Login / Sign up Form"),
      node("android.widget.EditText", [50, 300, 950, 400], d: "input-email", h: "Email", flags: ["clk", "foc"]),
      node("android.widget.EditText", [50, 450, 950, 550], t: "••••", d: "input-password", h: "Password", flags: ["clk", "pw"]),
      node("android.view.ViewGroup", [50, 600, 950, 700], d: "button-LOGIN", flags: ["clk"], k: [node("android.widget.TextView", [400, 620, 600, 680], t: "LOGIN")]),
      node("android.widget.Switch", [50, 800, 200, 900], d: "toggle", flags: ["chk", "chd", "clk"]),
      node("android.view.View", [0, 1000, 1000, 1500], t: "scrolled away") .merging(["hid": true]) { $1 },
    ])
  }

  @Test func textEqualToTheHintIsTheFieldsOwnWhenTheCompanionSendsIt() throws {
    let w = node("android.widget.FrameLayout", [0, 0, 1000, 2000], k: [
      node("android.widget.EditText", [50, 300, 950, 400], t: "Note", r: "a:id/body", h: "Note", flags: ["clk"]),
    ])
    #expect(try tree([w]).elements.first { $0.identifier == "body" }?.value == "Note")
    // `uiautomator dump` puts the hint in `text` while the field is empty, so there it stays unknown.
    let xml = #"<?xml version='1.0'?><hierarchy rotation="0"><node text="Note" hint="Note" resource-id="a:id/body" class="android.widget.EditText" enabled="true" bounds="[0,0][100,100]"/></hierarchy>"#
    #expect(try AndroidTree(xml: xml, density: 1, screenPx: Point(x: 100, y: 100)).elements.first { $0.identifier == "body" }?.value == nil)
  }

  @Test func anIconButtonIsNamedAfterItsIcon() throws {
    let w = node("android.widget.FrameLayout", [0, 0, 1000, 2000], k: [
      node("android.view.View", [0, 0, 100, 100], flags: ["clk"], k: [node("android.view.View", [20, 20, 80, 80], d: "Edit Day"), node("android.widget.Button", [0, 0, 100, 100])]),
      node("android.view.View", [0, 200, 100, 300], flags: ["clk"], k: [node("android.view.View", [20, 220, 80, 280], d: "icon-edit")]),       // a test id
      node("android.view.View", [0, 400, 100, 500], flags: ["clk"], k: [node("android.view.View", [0, 400, 50, 500], d: "Info"), node("android.widget.TextView", [50, 400, 100, 500], t: "Later")]),
      node("android.view.View", [0, 600, 100, 700], flags: ["clk"], k: [node("android.view.View", [0, 600, 50, 700], d: "One"), node("android.view.View", [50, 600, 100, 700], d: "Two")]),
    ])
    #expect(try tree([w]).elements.filter { $0.role == "button" && $0.children.isEmpty || $0.frame.width == 40 && $0.role == "button" }.map(\.label) == ["Edit Day", nil, "Later", nil])
  }

  @Test func ofTwoButtonsWithOneNameInOnePlaceTheUpperOneIsKept() throws {
    func more(_ x: Int, _ y: Int, _ id: String) -> [String: Any] { node("android.widget.ImageView", [x, y, x + 100, y + 100], d: "More options", r: "a:id/\(id)", flags: ["clk"]) }
    let covered = node("android.widget.FrameLayout", [0, 0, 1000, 2000], k: [more(900, 0, "toolbar"), more(900, 500, "row"), more(895, 5, "selection")])
    let t = try tree([covered])
    #expect(t.elements.map(\.identifier) == ["row", "selection"])
    #expect(t.targets.count == 2)
    // One inside the other is one thing with two names; side by side are two.
    let nested = node("android.widget.FrameLayout", [0, 0, 1000, 2000], k: [
      node("android.view.ViewGroup", [0, 0, 100, 100], d: "More options", r: "a:id/outer", flags: ["clk"], k: [more(0, 0, "inner")]), more(100, 0, "next")])
    #expect(try tree([nested]).elements.map(\.identifier) == ["outer", "inner", "next"])
  }

  @Test func aPermissionPromptIsReadWithoutWaitingForTheCompanion() throws {
    func capture(_ id: String, companion: Bool) -> AndroidADBDriver.Capture {
      let t = UITree(platform: .android, screenSize: Point(x: 1, y: 1), elements: [UIElement(ref: "e1", role: "button", label: "x", identifier: id, frame: Rect(x: 0, y: 0, width: 1, height: 1))], capturedAtMs: 0, captureMs: 0)
      return .init(tree: t, focusedRef: nil, screenHash: nil, doneAt: 0, targets: companion ? ["e1": .init(path: "0", bounds: [0, 0, 1, 1], cls: "c")] : [:])
    }
    let hidden: [String: Any] = ["ok": true, "windows": [Any](), "hidden": 1]
    #expect(AndroidADBDriver.isKeptFromIt(hidden, last: nil))
    #expect(AndroidADBDriver.isKeptFromIt(hidden, last: capture("home", companion: true)))
    #expect(AndroidADBDriver.isKeptFromIt(hidden, last: capture("permission_allow_button", companion: false)))
    // The dump showed the app itself, so the service is stuck. And no window at all, or the app's window, is not a prompt.
    #expect(!AndroidADBDriver.isKeptFromIt(hidden, last: capture("home", companion: false)))
    #expect(!AndroidADBDriver.isKeptFromIt(["ok": true, "windows": [Any]()], last: nil))
    #expect(!AndroidADBDriver.isKeptFromIt(["ok": true, "windows": [["w": 0]], "hidden": 1], last: nil))
  }

  @Test func mapsTheSameElementsAsTheUiautomatorPath() throws {
    let t = try tree([login])
    let by = Dictionary(uniqueKeysWithValues: t.elements.compactMap { e in (e.identifier ?? e.label).map { ($0, e) } })
    #expect(by["input-email"]?.role == "textField"); #expect(by["input-email"]?.label == "Email"); #expect(by["input-email"]?.value == nil)
    #expect(by["input-password"]?.role == "secureTextField"); #expect(by["input-password"]?.value == "••••")
    #expect(by["button-LOGIN"]?.role == "button"); #expect(by["button-LOGIN"]?.label == "LOGIN")
    #expect(by["toggle"]?.role == "switch"); #expect(by["toggle"]?.value == "1")
    #expect(by["Login / Sign up Form"]?.role == "text")
    #expect(by["scrolled away"] == nil)  // not visible to the user, like uiautomator
    // pixels become dp
    #expect(by["button-LOGIN"]?.frame == Rect(x: 20, y: 240, width: 360, height: 40))
    #expect(t.screen == Point(x: 400, y: 800))
    #expect(t.focusedRef == by["input-email"]?.ref)
  }

  @Test func rememberesWhereEachElementLives() throws {
    let t = try tree([login])
    let button = try #require(t.elements.first { $0.identifier == "button-LOGIN" })
    let target = try #require(t.targets[button.ref])
    #expect(target.path == "0.3"); #expect(target.bounds == [50, 600, 950, 700]); #expect(target.cls == "android.view.ViewGroup")
    let field = try #require(t.elements.first { $0.identifier == "input-password" })
    #expect(t.targets[field.ref]?.path == "0.2")
  }

  @Test func theTopWindowComesFirstAndPathsStartWithItsIndex() throws {
    let dialog = node("android.widget.FrameLayout", [100, 800, 900, 1200], k: [
      node("android.widget.TextView", [150, 850, 850, 950], t: "Allow the app to take pictures?", r: "com.android.permissioncontroller:id/permission_message"),
      node("android.widget.Button", [150, 1000, 850, 1100], t: "While using the app", r: "com.android.permissioncontroller:id/permission_allow_foreground_only_button", flags: ["clk"]),
    ])
    let t = try tree([dialog, login])
    #expect(t.elements.first?.label == "Allow the app to take pictures?")
    let allow = try #require(t.elements.first { $0.label == "While using the app" })
    #expect(t.targets[allow.ref]?.path == "0.1")
    let email = try #require(t.elements.first { $0.identifier == "input-email" })
    #expect(t.targets[email.ref]?.path == "1.1")
  }

  @Test func aNodeThatIsNullInTheReplyKeepsTheIndicesOfItsSiblings() throws {
    let root: [String: Any] = ["c": "android.widget.FrameLayout", "b": [0, 0, 1000, 2000],
                               "k": [NSNull(), node("android.widget.Button", [0, 0, 100, 100], t: "Go", flags: ["clk"])] as [Any]]
    let t = try tree([root])
    #expect(t.targets[try #require(t.elements.first).ref]?.path == "0.1")
  }

  @Test func aSidewaysScreenSwapsTheSize() throws {
    let t = try AndroidTree(companion: reply([login], rotation: 1), density: 2.5, screenPx: Point(x: 1000, y: 2000))
    #expect(t.screen == Point(x: 800, y: 400))
  }

  @Test func aReplyWithoutWindowsIsAnError() {
    #expect(throws: (any Error).self) { try AndroidTree(companion: ["ok": true], density: 2.5, screenPx: Point(x: 1000, y: 2000)) }
  }

  @Test func theUiautomatorPathHasNoTargets() throws {
    let xml = #"<?xml version='1.0'?><hierarchy rotation="0"><node text="Hi" resource-id="" class="android.widget.TextView" content-desc="" clickable="true" enabled="true" bounds="[0,0][100,100]"/></hierarchy>"#
    #expect(try AndroidTree(xml: xml, density: 1, screenPx: Point(x: 100, y: 100)).targets.isEmpty)
  }

  // MARK: ids and switches

  @Test func thePackageIdComesFromTheBrandAndIsAValidAndroidName() {
    #expect(AndroidCompanion.packageId == Brand.bundleIdentifier.replacingOccurrences(of: "-", with: "_") + ".companion")
    #expect(AndroidCompanion.packageId(bundleIdentifier: "com.my-corp.test-tool") == "com.my_corp.test_tool.companion")
    #expect(AndroidCompanion.serviceComponent == AndroidCompanion.packageId + "/companion.TreeService")
  }

  @Test func theEnvironmentCanTurnTheCompanionOff() {
    for v in ["off", "OFF", "0", "false", "no"] { #expect(AndroidCompanion.isDisabled([AndroidCompanion.envName("ANDROID_COMPANION"): v])) }
    #expect(!AndroidCompanion.isDisabled([:])); #expect(!AndroidCompanion.isDisabled([AndroidCompanion.envName("ANDROID_COMPANION"): "auto"]))
  }

  @Test func eachStateSaysWhatHappensNext() {
    #expect(AndroidCompanion.State.ready(1).isReady); #expect(!AndroidCompanion.State.notEnabled.isReady)
    #expect(AndroidCompanion.State.notInstalled(apkAvailable: false).description.contains("uiautomator"))
    #expect(AndroidCompanion.State.notInstalled(apkAvailable: true).description.contains("installs"))
    #expect(AndroidCompanion.State.outdated(0).description.contains("expected \(AndroidCompanion.version)"))
  }

  // MARK: the host side of the socket, against a fake companion on loopback

  /// Answers each request line with `answer(request)`; closes the connection when `answer` returns nil.
  private final class Fake: @unchecked Sendable {
    let port: Int; private let fd: Int32
    init(_ answer: @escaping @Sendable ([String: Any]) -> [String: Any]?) throws {
      let fd = socket(AF_INET, SOCK_STREAM, 0)
      var one: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, 4)
      var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1")); a.sin_port = 0
      _ = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
      listen(fd, 1)
      var len = socklen_t(MemoryLayout<sockaddr_in>.size)
      _ = withUnsafeMutablePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
      self.fd = fd; port = Int(UInt16(bigEndian: a.sin_port))
      let listener = fd
      DispatchQueue.global().async {
        let c = accept(listener, nil, nil)
        var noPipe: Int32 = 1; setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &noPipe, 4)
        var buf = [UInt8](repeating: 0, count: 4096), pending = Data()
        while c >= 0 {
          let n = recv(c, &buf, buf.count, 0)
          if n <= 0 { break }
          pending.append(contentsOf: buf[0..<n])
          while let nl = pending.firstIndex(of: 10) {
            let line = pending[..<nl]; pending = Data(pending[(nl + 1)...])
            guard let req = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let reply = answer(req),
                  var out = try? JSONSerialization.data(withJSONObject: reply) else { close(c); return }
            out.append(10); _ = out.withUnsafeBytes { send(c, $0.baseAddress, out.count, 0) }
          }
        }
        close(c)
      }
    }
    deinit { close(fd) }
  }

  @Test func theClientSpeaksLineDelimitedJSON() async throws {
    let fake = try Fake { req in req["op"] as? String == "ping" ? ["ok": true, "version": AndroidCompanion.version] : ["ok": false, "err": "unknown"] }
    defer { withExtendedLifetime(fake) {} }   // its deinit closes the listening socket; keep it for the whole test
    let client = try CompanionClient(port: fake.port)
    let pong = try await client.request(["op": "ping"])
    #expect(pong["ok"] as? Bool == true); #expect(pong["version"] as? Int == AndroidCompanion.version)
    #expect(try await client.request(["op": "nope"])["err"] as? String == "unknown")
  }

  @Test func aCompanionThatHangsUpIsAnErrorNotAHang() async throws {
    let fake = try Fake { _ in nil }
    defer { withExtendedLifetime(fake) {} }   // its deinit closes the listening socket; keep it for the whole test
    let client = try CompanionClient(port: fake.port)
    await #expect(throws: (any Error).self) { _ = try await client.request(["op": "tree"]) }
    await #expect(throws: (any Error).self) { _ = try await client.request(["op": "tree"]) }  // and stays one
  }

  @Test func nothingListeningIsAnError() {
    #expect(throws: (any Error).self) { _ = try CompanionClient(port: 1) }
  }

  @Test func attachingIsRefusedWhenTheEnvironmentTurnsTheCompanionOff() async {
    let name = AndroidCompanion.envName("ANDROID_COMPANION"); setenv(name, "off", 1); defer { unsetenv(name) }
    #expect(await AndroidCompanion.attach(adb: "/nonexistent/adb", serial: "emulator-5554") == nil)
    #expect(await AndroidCompanion.status(adb: "/nonexistent/adb", serial: "emulator-5554") == .disabledByEnvironment)
  }
}
