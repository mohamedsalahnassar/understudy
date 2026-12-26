import Foundation
import Testing
import UnderstudyCore
@testable import Engine

/// Shows whatever elements it is told to and remembers the labels it was tapped on.
final class PosterDevice: DeviceDriver, @unchecked Sendable {
  let info = SimulatedDevice.deviceInfo
  private let lock = NSLock()
  private var _elements: [UIElement], _tapped: [String] = [], _typed: [String] = []
  var elements: [UIElement] { get { lock.withLock { _elements } } set { lock.withLock { _elements = newValue } } }
  /// "row:label" of each tapped element, or the point.
  var tapped: [String] { lock.withLock { _tapped } }
  var typed: [String] { lock.withLock { _typed } }
  /// Called with the tapped element; returns the next screen.
  var onTap: (@Sendable (UIElement) -> [UIElement])?
  init(_ e: [UIElement]) { _elements = e }
  func launch(appId: String, resetState: Bool, arguments: [String]) async throws {}
  func terminate(appId: String) async throws {}
  func snapshot() async throws -> UITree { UITree(platform: .ios, screenSize: Point(x: 400, y: 800), elements: elements, capturedAtMs: 0, captureMs: 0) }
  func screenshot() async throws -> Screenshot { Screenshot(png: Data(), pixelWidth: 400, pixelHeight: 800, scale: 1, captureMs: 0) }
  func waitForSettle(quietMs: Int, timeoutMs: Int) async throws -> Double { 1 }
  func perform(_ action: DeviceAction, in tree: UITree?) async throws -> ActionOutcome {
    lock.withLock {
      switch action {
      case let .tapElement(ref):
        guard let t = tree?.element(ref) else { return }
        let row = _elements.first { $0.role == "text" && $0.frame.y == t.frame.y }?.label ?? "?"
        _tapped.append("\(row):\(t.label ?? t.identifier ?? t.role)")
        if let next = onTap?(t) { _elements = next }
      case let .tapPoint(p): _tapped.append("\(Int(p.x)),\(Int(p.y))")
      case let .typeText(_, text): _typed.append(text)
      default: break
      }
    }
    return ActionOutcome(ok: true, channel: "poster", injectMs: 0)
  }
}

func part(_ role: String, _ label: String?, id: String? = nil, value: String? = nil, _ x: Double, _ y: Double, enabled: Bool = true, children: [String] = []) -> UIElement {
  UIElement(ref: "", role: role, label: label, identifier: id, value: value, frame: Rect(x: x, y: y, width: 80, height: 40), enabled: enabled, children: children)
}
func numbered(_ e: [UIElement]) -> [UIElement] { e.enumerated().map { var x = $1; x.ref = "e\($0 + 1)"; return x } }
func screen(_ e: [UIElement]) -> UITree { UITree(platform: .ios, screenSize: Point(x: 400, y: 800), elements: numbered(e), capturedAtMs: 0, captureMs: 0) }

extension Bench {
  /// Runs a playbook on a screen instead of the simulated demo app.
  func run(on device: PosterDevice, _ p: Playbook, _ tweak: (inout RunRequest) -> Void = { _ in }) async throws -> RunResult {
    var r = RunRequest(playbookPath: p.path, policy: .offline, outputRoot: root.appendingPathComponent("runs").path, memoryRoot: root.appendingPathComponent("memory").path)
    tweak(&r)
    return try await Runner(device: device, lanes: lanes, memory: memory, sink: nil, secrets: secrets, timing: timing).run(p, request: r)
  }
}

/// Review item 1: an approval may only be replayed on the screen that was approved.
@Suite struct ApprovalDigestTests {
  static func orders(_ first: String, _ second: String) -> [UIElement] {
    numbered([part("text", "Order 1", 0, 100), part("text", first, 200, 100), part("text", "Order 2", 0, 200), part("text", second, 200, 200)])
  }

  @Test func swappedStatusesAreADifferentScreen() {
    #expect(screen(Self.orders("paid", "pending")).contentDigest() != screen(Self.orders("pending", "paid")).contentDigest())
    #expect(screen(Self.orders("paid", "pending")).contentDigest() == screen(Self.orders("paid", "pending")).contentDigest())
  }

  @Test func positionAndHierarchyCount() {
    let a = [part("other", nil, id: "row", 0, 0, children: ["e2"]), part("text", "x", 0, 100)]
    var moved = a; moved[1].frame.y = 140
    var loose = a; loose[0].children = []
    var jitter = a; jitter[1].frame.y = 100.2
    #expect(screen(a).contentDigest() != screen(moved).contentDigest())
    #expect(screen(a).contentDigest() != screen(loose).contentDigest())
    #expect(screen(a).contentDigest() == screen(jitter).contentDigest(), "sub-point layout noise")
    // Text can't be shifted from one attribute or element to the next without being noticed.
    #expect(screen([part("text", "a", id: "b", 0, 0)]).contentDigest() != screen([part("text", "b", id: "a", 0, 0)]).contentDigest())
  }

  @Test func swappedRowsGoBackToTheJudge() async throws {
    let b = Bench(), d = PosterDevice(Self.orders("paid", "pending"))
    b.lanes.judge = StubJudge(passes: true)
    let p = Bench.playbook(when: [], then: ["the earliest order is paid"])
    #expect(try await b.run(on: d, p).status == .passed)
    #expect(try await b.run(on: d, p) { $0.expectZeroModelCalls = true }.status == .passed)
    d.elements = Self.orders("pending", "paid")
    let no = StubJudge(passes: false); b.lanes.judge = no
    let r = try await b.run(on: d, p)
    #expect(r.status == .failed)
    #expect(!no.seen.isEmpty)
  }

  @Test func whatTheTreeCannotDescribeIsNeverReplayed() async throws {
    // The order is the same, but nothing in the tree says what the picture shows.
    let b = Bench(), d = PosterDevice(numbered([part("text", "Order 1", 0, 100), part("image", nil, id: "status-icon", 200, 100)]))
    let judge = StubJudge(passes: true); b.lanes.judge = judge
    let p = Bench.playbook(when: [], then: ["the order was delivered"])
    for _ in 1...2 { #expect(try await b.run(on: d, p).modelCalls == 1) }
    #expect(judge.seen.count == 2)
    for t in ["the second option is selected", "a spinner is displayed", "the terms box is checked", "the map shows the route"] { #expect(StepLanguage.dependsOnLooks(t), "\(t)") }
  }

  @Test func memoryOfAnOlderFormatIsIgnored() throws {
    let b = Bench()
    let k = MemoryKey(playbookId: "wdio.login", platform: .ios, scenario: "s", step: "x", signature: "screen:1")
    try b.memory.record(k, assertion: Assertion(kind: .freeform, statement: "x"), lane: .judge)
    #expect(b.memory.count == 1)
    let url = b.memory.url
    for old in 1..<DecisionMemory.version {
      var file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
      file["version"] = old
      try JSONSerialization.data(withJSONObject: file).write(to: url)
      #expect(b.memory.count == 0, "version \(old)")
    }
    #expect(DecisionMemory.version >= 3)
  }
}

/// Review item 2: a remembered target must be the same thing, not the thing that now has its place.
@Suite struct RememberedTargetTests {
  /// A list where every row has the same button.
  static func list(_ names: [String]) -> [UIElement] {
    numbered(names.enumerated().flatMap { i, n in [part("text", n, 0, Double(100 + i * 60)), part("button", "Add", 300, Double(100 + i * 60))] })
  }
  static func addButton(_ row: String) -> StubTree {
    StubTree { ctx in
      let i = ctx.tree.elements.firstIndex { $0.label == row }
      return i.map { .act([PlannedAction(kind: .tap, ref: ctx.tree.elements[$0 + 1].ref)]) } ?? .unsupported(reason: "no \(row)")
    }
  }
  static let p = Bench.playbook(when: ["I add milk to the basket"], then: ["I should see \"Milk\""])
  func bench(_ t: StubTree) -> Bench { let b = Bench(); b.lanes.heuristic = OnlyChecks(); b.lanes.tree = t; return b }

  @Test func aReorderedListIsResolvedAgain() async throws {
    let b = bench(Self.addButton("Milk")), d = PosterDevice(Self.list(["Bread", "Milk", "Eggs"]))
    #expect(try await b.run(on: d, Self.p).modelCalls == 1)
    let same = try await b.run(on: d, Self.p) { $0.expectZeroModelCalls = true }
    #expect((same.status, same.memoryHits) == (.passed, 1), "the same list replays")
    for order in [["Milk", "Bread", "Eggs"], ["Bread", "Eggs", "Milk"], ["Eggs", "Milk", "Bread"], ["Bread", "Milk"]] {
      d.elements = Self.list(order)
      #expect(try await b.run(on: d, Self.p).status == .passed)
    }
    #expect(Set(d.tapped) == ["Milk:Add"], "\(d.tapped)")
  }

  @Test func positionAloneIsNotRemembered() async throws {
    // Nothing tells these three apart but their place.
    let t = screen([part("button", "Add", 0, 0), part("button", "Add", 0, 60), part("button", "Add", 0, 120)])
    let l = ElementResolver.locator(for: t.elements[1], in: t)
    #expect(!l.isReplayable)
    #expect(ElementResolver.resolve(l, in: t) == nil)
    let b = bench(StubTree { _ in .act([PlannedAction(kind: .tap, ref: "e2")]) })
    let d = PosterDevice(t.elements + [part("text", "Milk", 0, 300)])
    _ = try await b.run(on: d, Self.p)
    #expect(b.memory.count == 0)
  }

  @Test func anIdentifierWithAnotherLabelIsAnotherTarget() async throws {
    let b = bench(StubTree { ctx in .act([PlannedAction(kind: .tap, ref: ctx.tree.elements.first { $0.label == "Pay now" }?.ref ?? "e9")]) })
    let d = PosterDevice(numbered([part("text", "Milk", 0, 0), part("button", "Pay now", id: "primary", 0, 60)]))
    #expect(try await b.run(on: d, Self.p).status == .passed)
    #expect(try await b.run(on: d, Self.p).memoryHits == 1)
    d.elements = numbered([part("text", "Milk", 0, 0), part("button", "Delete account", id: "primary", 0, 60)])
    #expect(try await b.run(on: d, Self.p).status == .failed)
    #expect(Set(d.tapped) == ["?:Pay now"], "\(d.tapped)")
  }

  @Test func aBarePointIsOnlyReplayedOnTheSameContent() async throws {
    // The vision lane hit something that is no control in the tree, so only its position could be remembered.
    func list(_ names: [String]) -> [UIElement] { numbered(names.enumerated().map { part("text", $1, 0, Double(100 + $0 * 60)) }) }
    let b = Bench(); b.lanes.heuristic = OnlyChecks(); b.lanes.vision = StubVision(point: Point(x: 40, y: 120))
    let d = PosterDevice(list(["Milk", "Bread"])), p = Bench.playbook(when: ["I open the milk row"], then: ["I should see \"Milk\""])
    #expect(try await b.run(on: d, p).modelCalls == 1)
    #expect(try await b.run(on: d, p).modelCalls == 0)
    d.elements = list(["Bread", "Milk"])
    #expect(try await b.run(on: d, p).memoryHits == 0)
  }

  @Test func aLaterActionDoesNotSettleForALookalike() async throws {
    // The first tap replaces the screen. "Save" is gone; "Save as template" must not be tapped instead.
    let d = PosterDevice(numbered([part("button", "Edit", 0, 0), part("button", "Save", 0, 60)]))
    d.onTap = { _ in numbered([part("button", "Save as template", 0, 0), part("text", "Milk", 0, 60)]) }
    let b = bench(StubTree { _ in .act([PlannedAction(kind: .tap, ref: "e1"), PlannedAction(kind: .tap, ref: "e2")]) })
    let r = try await b.run(on: d, Self.p)
    #expect(r.scenarios[0].steps[0].deviation == .elementNotFound)
    #expect(d.tapped == ["?:Edit"])
  }
}

/// Reads checks like PhraseDecider and leaves every action to the models.
struct OnlyChecks: StepDecider {
  let name = "checks"
  func decide(_ ctx: StepContext) async throws -> (StepIntent, ModelUsage) {
    let r = try await PhraseDecider().decide(ctx)
    if case .assert = r.0 { return r }
    return (.unsupported(reason: "an action"), r.1)
  }
}

/// Review item 3: steps that only differ in which secret they use, or in their table, are different steps.
@Suite struct MemoryKeyTests {
  static let fields = numbered([part("secureTextField", "Password", id: "pw", 0, 0), part("text", "Milk", 0, 60)])

  @Test func differentSecretsDoNotShareAMemory() async throws {
    let b = Bench(), d = PosterDevice(Self.fields)
    let data = ["oldPassword": "first-secret", "newPassword": "second-secret"]
    func p(_ name: String) -> Playbook { Bench.playbook(when: ["I enter \"${\(name)}\" into the \"pw\" field"], then: ["I should see \"Milk\""], data: data) }
    #expect(try await b.run(on: d, p("oldPassword")).status == .passed)
    let r = try await b.run(on: d, p("newPassword"))
    #expect((r.status, r.memoryHits) == (.passed, 0))
    #expect(d.typed == ["first-secret", "second-secret"])
    #expect(b.memory.count == 2)
    #expect(try await b.run(on: d, p("newPassword")).memoryHits == 1)
    #expect(d.typed.last == "second-secret")
    #expect(Set(b.memory.all.map(\.step)) == ["I enter \"${oldPassword}\" into the \"pw\" field", "I enter \"${newPassword}\" into the \"pw\" field"])
    #expect(!b.everythingWritten().contains("-secret"))
  }

  @Test func theKeywordIsPartOfTheKey() {
    func id(_ k: StepKeyword) -> String { MemoryKey(playbookId: "p", platform: .ios, scenario: "s", keyword: k, step: "the menu is open", signature: "x").id }
    #expect(id(.given) != id(.then))
    // And nothing can slide from one field into the next.
    let a = MemoryKey(playbookId: "p", platform: .ios, scenario: "s\u{1F}t", step: "x", signature: "y"), b = MemoryKey(playbookId: "p", platform: .ios, scenario: "s", step: "t\u{1F}x", signature: "y")
    #expect(a.id != b.id)
  }

  @Test func aStepsTableIsPartOfTheKey() async throws {
    let b = Bench(), d = PosterDevice(Self.fields)
    b.lanes.heuristic = OnlyChecks()
    b.lanes.tree = StubTree { ctx in .act([PlannedAction(kind: .type, ref: "e1", text: ctx.step.dataTable?[0][1])]) }
    for city in ["Cairo", "Dubai"] {
      var p = Bench.playbook(when: ["I fill in the form"], then: ["I should see \"Milk\""])
      p.scenarios[0].steps[0].dataTable = [["city", city]]
      #expect(try await b.run(on: d, p).status == .passed)
    }
    #expect(d.typed == ["Cairo", "Dubai"])
  }
}
