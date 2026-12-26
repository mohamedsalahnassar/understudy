import Foundation
import Testing
import UnderstudyCore
@testable import Engine

private extension Bench {
  var work: URL { root }
  var store: ProposalStore { ProposalStore(root: root) }
  /// Accepts or rejects the way the CLI does, whether or not the store already applies decisions itself.
  func accept(_ id: String) throws { let p = try store.accept(id: id); try DecisionMemory.apply(p, workDir: root) }
  func reject(_ id: String) throws { let p = try store.reject(id: id); try DecisionMemory.discard(p, workDir: root) }
}
private extension RunResult {
  var steps: [StepResult] { scenarios.flatMap(\.steps) }
  var why: Comment { "\(steps.map { "\($0.status) \($0.deviation) \($0.change?.kind.rawValue ?? "-") \($0.message ?? "")" })" }
}

/// A shop in four screens. Every tap leads to the next one; what a screen looks like is up to the test.
private enum Shop {
  static func home(_ button: UIElement = part("button", "Cart", id: "cart", 300, 100)) -> [UIElement] {
    numbered([part("text", "Shop", id: "home-title", 0, 40), part("text", "Milk", 0, 200), part("text", "Bread", 0, 260), button, part("button", "Help", id: "help", 300, 700)])
  }
  static func cart(_ button: UIElement = part("button", "Checkout", id: "checkout", 200, 600)) -> [UIElement] {
    numbered([part("text", "Your cart", id: "cart-title", 0, 40), part("text", "Total", 0, 400), part("text", "12.50", 200, 400), button, part("button", "Coupon", id: "coupon", 200, 500)])
  }
  static let done = numbered([part("text", "Thank you", id: "done-title", 0, 40), part("button", "Home", id: "home", 200, 600), part("text", "Order 7", 0, 200)])
  static let news = numbered([part("text", "What's new", 0, 60), part("text", "Faster search", 0, 200), part("button", "Continue", id: "go-on", 200, 740)])
  static let login = numbered([part("text", "Welcome", 0, 40), part("textField", "Email", id: "email", 0, 200), part("secureTextField", "Password", id: "pw", 0, 260), part("button", "Sign in", id: "sign-in", 0, 400)])

  /// `between` comes up after the first tap and goes away with its button.
  static func device(home: [UIElement] = Shop.home(), cart: [UIElement] = Shop.cart(), done: [UIElement] = Shop.done, between: [UIElement]? = nil) -> PosterDevice {
    let d = PosterDevice(home)
    d.onTap = { e in
      switch e.identifier {
      case "cart", "basket": return between ?? cart
      case "go-on": return cart
      case "checkout", "pay", "buy": return done
      default: return numbered([part("text", "Help page", 0, 0), part("text", "Nothing here", 0, 60)])
      }
    }
    return d
  }
  static let p = Bench.playbook(when: ["I tap \"Cart\"", "I tap \"Checkout\""], then: ["I should see \"Thank you\""])
}

/// Says "renamed" controls by their job, like a model would.
private func finder(_ names: [String: String]) -> StubTree {
  StubTree { ctx in
    for (word, id) in names where ctx.step.text.contains(word) {
      if let e = ctx.tree.elements.first(where: { $0.identifier == id }) { return .act([PlannedAction(kind: .tap, ref: e.ref)]) }
    }
    return .unsupported(reason: "not on this screen")
  }
}

@Suite struct ProposalFlowTests {
  static let renamed = Shop.cart(part("button", "Pay now", id: "pay", 200, 600))

  /// The button named in the step is gone: a model that taps something else must not make the step pass.
  /// A heading that shares a word with the target ("Order confirmed" for "Place order") is not that control.
  @Test func aHeadingWithAWordInCommonIsNotTheControl() async throws {
    let device = PosterDevice(numbered([part("text", "Order confirmed", id: "screen-title", 0, 40), part("button", "Continue shopping", 0, 600)]))
    let bench = Bench()
    bench.lanes.vision = StubVision(point: Point(x: 30, y: 60))
    let r = try await bench.run(on: device, Bench.playbook(when: ["I tap \"Place order\""], then: ["I should see \"Order confirmed\""]))
    #expect((r.status, r.scenarios[0].steps[0].deviation) == (.failed, .elementNotFound), r.why)
  }

  @Test func aNamedTargetThatIsGoneIsNotTappedElsewhere() async throws {
    let device = PosterDevice(numbered([part("text", "Order confirmed", 0, 40), part("button", "Continue shopping", 0, 600)]))
    let bench = Bench()
    bench.lanes.vision = StubVision(point: Point(x: 200, y: 780))      // nothing is there
    let r = try await bench.run(on: device, Bench.playbook(when: ["I tap \"Place order\""], then: ["I should see \"Order confirmed\""]))
    let s = r.scenarios[0].steps[0]
    #expect((r.status, s.status, s.deviation) == (.failed, .failed, .elementNotFound), r.why)
  }

  @Test func aRenamedControlIsAProposalAndLeavesMemoryAlone() async throws {
    let b = Bench()
    #expect(try await b.run(on: Shop.device(), Shop.p).status == .passed)
    let before = b.memory.all.map(\.actions)
    b.lanes.tree = finder(["Checkout": "pay"])
    let r = try await b.run(on: Shop.device(cart: Self.renamed), Shop.p), s = r.steps[1]
    #expect(r.status == .passed, r.why)
    #expect((s.change?.kind, s.pendingReview) == (.renamed, true))
    #expect(r.steps[0].pendingReview == nil && r.steps[0].change == nil && r.steps[2].pendingReview == nil)
    let p = try #require(r.proposals?.first)
    #expect(r.proposals?.count == 1)
    #expect((p.kind, p.stepIndex, p.state) == (.renamed, 2, .pending))
    #expect(p.playbookEdit?.contains("I tap \"Pay now\"") == true, "\(p)")
    #expect((p.before, p.after) == ("tap \"Checkout\" (id=checkout)", "tap \"Pay now\" (id=pay)"))
    #expect(p.evidence == ["steps/001.png", "steps/002.png", "steps/002.tree.json"])
    #expect(b.store.list(state: .pending).map(\.id) == [p.id])
    #expect(b.memory.all.map(\.actions) == before, "the approved decision is untouched")
  }

  @Test func pendingDecisionsReplayWithoutAModelButStayPending() async throws {
    let b = Bench()
    _ = try await b.run(on: Shop.device(), Shop.p)
    b.lanes.tree = finder(["Checkout": "pay"])
    let first = try await b.run(on: Shop.device(cart: Self.renamed), Shop.p)
    #expect(first.modelCalls == 1)
    for _ in 1...2 {
      let r = try await b.run(on: Shop.device(cart: Self.renamed), Shop.p) { $0.expectZeroModelCalls = true }
      #expect(r.status == .passed, r.why)
      #expect((r.modelCalls, r.steps[1].pendingReview, r.proposals?.map(\.id)) == (0, true, first.proposals?.map(\.id)))
    }
    #expect(b.store.list().count == 1, "one change, one proposal")
  }

  @Test func acceptingMakesItTheApprovedWay() async throws {
    let b = Bench()
    _ = try await b.run(on: Shop.device(), Shop.p)
    b.lanes.tree = finder(["Checkout": "pay"])
    let p = try #require(try await b.run(on: Shop.device(cart: Self.renamed), Shop.p).proposals?.first)
    try b.accept(p.id)
    #expect(b.memory.pendingCount == 0)
    let r = try await b.run(on: Shop.device(cart: Self.renamed), Shop.p) { $0.expectZeroModelCalls = true }
    #expect(r.status == .passed, r.why)
    #expect((r.steps[1].pendingReview, r.steps[1].change == nil, r.proposals == nil, r.memoryHits) == (nil, true, true, 2))
    #expect(b.memory.all.compactMap { $0.actions?.first?.locator?.label } == ["Cart", "Pay now"])
  }

  @Test func rejectingMakesTheStepFail() async throws {
    let b = Bench()
    _ = try await b.run(on: Shop.device(), Shop.p)
    b.lanes.tree = finder(["Checkout": "pay"])
    let p = try #require(try await b.run(on: Shop.device(cart: Self.renamed), Shop.p).proposals?.first)
    try b.reject(p.id)
    let d = Shop.device(cart: Self.renamed), r = try await b.run(on: d, Shop.p)
    #expect((r.steps[1].status, r.steps[1].deviation) == (.failed, .elementNotFound))
    #expect(r.steps[1].message?.contains("rejected in review") == true)
    #expect(d.tapped == ["?:Cart"])
    #expect(try await b.run(on: Shop.device(), Shop.p).status == .passed, "the approved way still works")
  }

  @Test func withoutAModelTheStepFailsWithAProposalThatFixesTheNextRun() async throws {
    let b = Bench()
    _ = try await b.run(on: Shop.device(), Shop.p)
    let d = Shop.device(cart: Self.renamed), r = try await b.run(on: d, Shop.p)
    #expect((r.status, r.steps[1].change?.kind, r.steps[1].pendingReview) == (.failed, .renamed, nil), r.why)
    #expect(d.tapped == ["?:Cart"], "a guess by place is never tapped")
    try b.accept(try #require(r.proposals?.first).id)
    #expect(try await b.run(on: Shop.device(cart: Self.renamed), Shop.p).status == .passed)
  }

  @Test func noMemoryDoesNotReplaceTheApprovedWayEither() async throws {
    let b = Bench()
    _ = try await b.run(on: Shop.device(), Shop.p)
    b.lanes.tree = finder(["Checkout": "pay"])
    let r = try await b.run(on: Shop.device(cart: Self.renamed), Shop.p) { $0.useMemory = false }
    #expect((r.status, r.steps[1].pendingReview) == (.passed, true), r.why)
    #expect(b.memory.all.compactMap { $0.actions?.first?.locator?.label } == ["Cart", "Checkout"])
  }

  @Test func noRecordStoresNothing() async throws {
    let b = Bench()
    _ = try await b.run(on: Shop.device(), Shop.p)
    b.lanes.tree = finder(["Checkout": "pay"])
    let r = try await b.run(on: Shop.device(cart: Self.renamed), Shop.p) { $0.recordMemory = false }
    #expect(r.proposals?.count == 1)
    #expect(b.store.list().isEmpty && b.memory.pendingCount == 0)
  }

  @Test func aFailedScenarioDoesNotProveItsChanges() async throws {
    let b = Bench()
    _ = try await b.run(on: Shop.device(), Shop.p)
    b.lanes.tree = finder(["Checkout": "pay"])
    let broken = numbered([part("text", "Something else", 0, 40), part("text", "x", 0, 90)])
    let r = try await b.run(on: Shop.device(cart: Self.renamed, done: broken), Shop.p)
    #expect(r.status == .failed)
    #expect(r.proposals?.first?.summary.contains("failed at a later step") == true)
    let k = MemoryKey(playbookId: "wdio.login", platform: .ios, scenario: "Login", step: "I tap \"Checkout\"", signature: screen(Self.renamed).signature())
    #expect(b.memory.pendingDecision(k, in: screen(Self.renamed)) == nil)
  }

  @Test func theResultCarriesItAsJSON() async throws {
    let b = Bench(), rec = Recorder()
    _ = try await b.run(on: Shop.device(), Shop.p)
    b.lanes.tree = finder(["Checkout": "pay"])
    let r = try await Runner(device: Shop.device(cart: Self.renamed), lanes: b.lanes, memory: b.memory, sink: rec, timing: Bench.shortWindows)
      .run(Shop.p, request: RunRequest(playbookPath: "/p", outputRoot: b.root.appendingPathComponent("runs").path, memoryRoot: b.root.appendingPathComponent("memory").path))
    let json = String(decoding: try EngineJSON.encoder().encode(r), as: UTF8.self)
    for k in ["\"change\":{", "\"pendingReview\":true", "\"proposals\":["] { #expect(json.contains(k), "\(k)") }
    #expect(rec.events.contains { if case let .stepFinished(s) = $0 { return s.change?.kind == .renamed && s.pendingReview == true }; return false })
    #expect(try EngineJSON.loadResult(runDir: b.dir(r)).proposals?.count == 1)
  }
}

@Suite struct ClassificationTests {
  /// Records on the original, then runs on `d` without any model.
  private func after(_ d: PosterDevice, _ p: Playbook = Shop.p, _ lanes: (Bench) -> Void = { _ in }) async throws -> (RunResult, Bench) {
    let b = Bench()
    let first = try await b.run(on: Shop.device(), p)
    #expect(first.status == .passed, first.why)
    #expect(first.steps.allSatisfy { $0.change == nil })
    lanes(b)
    return (try await b.run(on: d, p), b)
  }

  @Test func nothingChangedMeansNothingIsSaid() async throws {
    let (r, b) = try await after(Shop.device())
    #expect(r.status == .passed && r.steps.allSatisfy { $0.change == nil && $0.pendingReview == nil } && r.proposals == nil)
    #expect(b.store.list().isEmpty)
    // Other contents, more lines and a page that starts lower are no app change.
    var home = Shop.home(); for i in home.indices { home[i].frame.y += 35 }
    home = numbered(home + [part("text", "Eggs", 0, 500)])
    let (shifted, _) = try await after(Shop.device(home: home))
    #expect(shifted.status == .passed && shifted.steps.allSatisfy { $0.change == nil }, shifted.why)
  }

  @Test func aMovedControlIsReportedOnceAndNeedsNoReview() async throws {
    let moved = Shop.cart(part("button", "Checkout", id: "checkout", 200, 100))
    let (r, b) = try await after(Shop.device(cart: moved))
    #expect((r.status, r.steps[1].change?.kind, r.steps[1].pendingReview, r.steps[1].lane) == (.passed, .moved, nil, .memory), r.why)
    #expect(try await b.run(on: Shop.device(cart: moved), Shop.p).steps[1].change == nil)
  }

  @Test func aNewIdUnderTheSameLabel() async throws {
    let (r, _) = try await after(Shop.device(cart: Shop.cart(part("button", "Checkout", id: "buy", 200, 600))))
    #expect((r.status, r.steps[1].change?.kind, r.steps[1].pendingReview) == (.passed, .renamed, true), r.why)
    #expect((r.proposals?.first?.before, r.proposals?.first?.after) == ("tap \"Checkout\" (id=checkout)", "tap \"Checkout\" (id=buy)"))
  }

  @Test func aNewLabelUnderTheSameIdShowsInBeforeAndAfter() async throws {
    let (r, _) = try await after(Shop.device(cart: Shop.cart(part("button", "To payment", id: "checkout", 200, 600)))) { $0.lanes.tree = finder(["Checkout": "checkout"]) }
    #expect((r.status, r.steps[1].change?.kind) == (.passed, .renamed), r.why)
    #expect((r.proposals?.first?.before, r.proposals?.first?.after) == ("tap \"Checkout\" (id=checkout)", "tap \"To payment\" (id=checkout)"))
  }

  @Test func anInsertedScreenWithOneWayOnIsPassedAndProposed() async throws {
    let d = Shop.device(between: Shop.news), (r, b) = try await after(d)
    #expect((r.status, r.steps[1].change?.kind, r.steps[1].pendingReview, r.modelCalls) == (.passed, .insertedStep, true, 0), r.why)
    #expect(d.tapped == ["?:Cart", "?:Continue", "?:Checkout"])
    let p = try #require(r.proposals?.first)
    #expect(p.playbookEdit == "add before this step: When I tap \"Continue\"")
    try b.accept(p.id)
    let next = try await b.run(on: Shop.device(between: Shop.news), Shop.p)
    #expect((next.status, next.steps[1].pendingReview, next.memoryHits) == (.passed, nil, 2), next.why)
    #expect(try await b.run(on: Shop.device(), Shop.p).memoryHits == 2, "the app without that screen still replays")
  }

  @Test(arguments: ["Accept all", "Delete account", "Buy now"]) func aScreenThatAsksForADecisionIsNotAnswered(_ label: String) async throws {
    let ask = numbered([part("text", "Before you go on", 0, 60), part("text", "We changed our terms", 0, 200), part("button", label, id: "go-on", 200, 740)])
    let d = Shop.device(between: ask), (r, _) = try await after(d)
    #expect(r.steps[1].status == .failed)
    #expect(d.tapped == ["?:Cart"])
    #expect(r.steps[1].change?.kind == (label == "Accept all" ? .insertedStep : .unknown))
  }

  @Test func aSignInScreenIsAMissingPrecondition() async throws {
    let tree = finder(["Checkout": "sign-in"])
    let d = Shop.device(between: Shop.login), (r, _) = try await after(d) { $0.lanes.tree = tree }
    #expect((r.steps[1].status, r.steps[1].change?.kind) == (.failed, .preconditionMissing), r.why)
    #expect(r.proposals?.first?.playbookEdit?.contains("requires") == true)
    #expect(tree.seen.isEmpty, "a model could only find something else to tap")
  }

  @Test func aButtonThatDoesNothingIsARegressionOfTheAppAndNotHealed() async throws {
    let d = PosterDevice(Shop.home()); d.onTap = { _ in Shop.home() }
    let (r, _) = try await after(d) { $0.lanes.tree = finder(["Checkout": "help"]) }
    #expect((r.steps[1].status, r.steps[1].change?.kind) == (.failed, .regression), r.why)
    #expect(r.proposals == nil && d.tapped == ["?:Cart"])
  }

  @Test func aControlThatIsGoneIsARegression() async throws {
    let (r, _) = try await after(Shop.device(cart: Shop.cart(part("text", "Sold out", 0, 720))))
    #expect((r.steps[1].status, r.steps[1].change?.kind) == (.failed, .regression), r.why)
    #expect(r.proposals == nil)
  }

  @Test func aDisabledControlIsARegression() async throws {
    let d = Shop.device(cart: Shop.cart(part("button", "Checkout", id: "checkout", 200, 600, enabled: false))), (r, _) = try await after(d)
    #expect((r.steps[1].status, r.steps[1].deviation, r.steps[1].change?.kind) == (.failed, .actionFailed, .regression), r.why)
    #expect(d.tapped == ["?:Cart"])
  }

  @Test func aSkippedScreenIsARemovedStep() async throws {
    // Home now leads straight to the last screen.
    let p = Bench.playbook(when: ["I tap \"Cart\"", "I tap \"Checkout\"", "I tap \"Home\""], then: ["I should see \"Help page\""])
    let d = PosterDevice(Shop.home()); d.onTap = { $0.identifier == "cart" ? Shop.done : Shop.home() }
    let (r, _) = try await after(d, p)
    #expect((r.steps[1].status, r.steps[1].change?.kind) == (.failed, .removedStep), r.why)
  }

  @Test func anotherLayoutIsABranchAndKeepsBothWays() async throws {
    let b = Bench()
    _ = try await b.run(on: Shop.device(), Shop.p)
    b.lanes.tree = finder(["Checkout": "pay"])
    let other = numbered([part("text", "Basket", 0, 40), part("text", "To pay", 0, 90), part("text", "12.50", 0, 150), part("button", "Express", id: "pay", 0, 200), part("link", "Edit", id: "edit", 0, 300)])
    let r = try await b.run(on: Shop.device(cart: other), Shop.p)
    #expect((r.status, r.steps[1].change?.kind, r.steps[1].pendingReview) == (.passed, .branch, true), r.why)
    try b.accept(try #require(r.proposals?.first).id)
    for cart in [Shop.cart(), other] { #expect(try await b.run(on: Shop.device(cart: cart), Shop.p) { $0.expectZeroModelCalls = true }.memoryHits == 2) }
  }

  @Test func aModelIsOnlyAskedWhenNoRuleFitsAndCanOnlyNameAKind() async throws {
    let odd = numbered([part("text", "Pick a place", 0, 40), part("cell", "North", 0, 100), part("cell", "South", 0, 200), part("cell", "West", 0, 300)])
    for passes in [true, false] {
      let judge = StubJudge(passes: passes)
      let (r, _) = try await after(Shop.device(between: odd)) { $0.lanes.judge = judge }
      #expect((r.steps[1].status, r.steps[1].change?.kind) == (.failed, passes ? .preconditionMissing : .unknown), r.why)
      #expect(judge.seen.count == (passes ? 1 : ChangeClassifier.questions.count))
    }
    let silent = StubJudge(passes: true)
    _ = try await after(Shop.device(between: Shop.login)) { $0.lanes.judge = silent }
    #expect(silent.seen.isEmpty)
  }

  @Test func aStepWithoutMemoryIsNotClassified() async throws {
    let r = try await Bench().run(on: Shop.device(), Bench.playbook(when: ["I tap \"Wish list\""]))
    #expect(r.status == .failed && r.steps[0].change == nil)
  }
}

/// The promise of the product: what counts as success is never adapted to the app.
@Suite struct NoHealedAssertionTests {
  @Test func aRenamedButtonThatACheckNamesFails() async throws {
    let p = Bench.playbook(when: ["I tap \"Cart\""], then: ["I should see \"Checkout\""]), b = Bench()
    #expect(try await b.run(on: Shop.device(), p).status == .passed)
    // Every model would say yes, and would know where the button went.
    b.lanes.tree = finder(["Checkout": "pay"]); b.lanes.judge = StubJudge(passes: true); b.lanes.vision = StubVision(point: Point(x: 240, y: 620))
    let r = try await b.run(on: Shop.device(cart: ProposalFlowTests.renamed), p), s = r.steps[1]
    #expect((r.status, s.status, s.deviation, s.change?.kind, s.pendingReview) == (.failed, .failed, .assertionFailed, .regression, nil), r.why)
    #expect(r.modelCalls == 0 && r.proposals == nil)
  }

  @Test func aCheckThatNeverHeldIsNotCalledARegression() async throws {
    let r = try await Bench().run(on: Shop.device(), Bench.playbook(when: ["I tap \"Cart\""], then: ["I should see \"Free shipping\""]))
    #expect((r.steps[1].deviation, r.steps[1].change?.kind) == (.assertionFailed, .unknown))
  }

  @Test func anAcceptedRenameDoesNotTouchTheCheck() async throws {
    let p = Bench.playbook(when: ["I tap \"Cart\"", "I tap \"Checkout\""], then: ["I should see \"Checkout\""]), b = Bench()
    let shop = { (cart: [UIElement]) in PosterDevice(Shop.home()).then { $0.onTap = { _ in cart } } }
    #expect(try await b.run(on: shop(Shop.cart()), p).status == .passed)
    b.lanes.tree = finder(["Checkout": "pay"])
    let r = try await b.run(on: shop(ProposalFlowTests.renamed), p)
    #expect((r.status, r.steps[1].pendingReview, r.steps[2].status, r.steps[2].pendingReview) == (.failed, true, .failed, nil), r.why)
    try b.accept(try #require(r.proposals?.first).id)
    let again = try await b.run(on: shop(ProposalFlowTests.renamed), p)
    #expect((again.steps[1].status, again.steps[2].deviation, again.steps[2].change?.kind) == (.passed, .assertionFailed, .regression), again.why)
  }

  @Test func aThenStepThatActsIsNotCarriedOutInAnotherWay() async throws {
    let p = Bench.playbook(when: ["I tap \"Cart\""], then: ["I tap \"Checkout\"", "I should see \"Thank you\""]), b = Bench()
    #expect(try await b.run(on: Shop.device(), p).status == .passed)
    b.lanes.tree = finder(["Checkout": "pay"])
    let d = Shop.device(cart: ProposalFlowTests.renamed), r = try await b.run(on: d, p), s = r.steps[1]
    #expect((s.status, s.deviation, s.pendingReview) == (.failed, .assertionFailed, nil), r.why)
    #expect([ChangeKind.regression, .unknown].contains(s.change?.kind))
    #expect(d.tapped == ["?:Cart"] && r.proposals == nil)
    // Nor is a new screen in front of it tapped away.
    let n = Shop.device(between: Shop.news), q = try await b.run(on: n, p)
    #expect(q.steps[1].status == .failed && q.steps[1].pendingReview == nil && n.tapped == ["?:Cart"], q.why)
  }

  @Test func aNewScreenInFrontOfACheckIsNotTappedAway() async throws {
    let p = Bench.playbook(when: ["I tap \"Cart\""], then: ["I should see \"Total\""]), b = Bench()
    #expect(try await b.run(on: Shop.device(), p).status == .passed)
    let d = Shop.device(between: Shop.news), r = try await b.run(on: d, p)
    #expect((r.steps[1].status, r.steps[1].deviation, r.steps[1].change?.kind) == (.failed, .assertionFailed, .regression), r.why)
    #expect(d.tapped == ["?:Cart"])
  }

  @Test func aThenStepNeverAsksTheTreeModel() async throws {
    let b = Bench(), tree = StubTree { _ in .act([PlannedAction(kind: .tap, ref: "e4")]) }, judge = StubJudge(passes: true)
    b.lanes.tree = tree; b.lanes.planner = tree; b.lanes.judge = judge
    let d = Shop.device(), r = try await b.run(on: d, Bench.playbook(when: [], then: ["the shop lists some food"]))
    #expect(r.status == .passed && r.modelCalls == 1 && r.steps[0].lane == .judge, r.why)
    #expect(tree.seen.isEmpty && d.tapped.isEmpty)
    b.lanes.judge = nil
    #expect(try await b.run(on: d, Bench.playbook(when: [], then: ["the shop lists some drinks"])).steps[0].status == .error)
    #expect(tree.seen.isEmpty)
  }
}

private extension PosterDevice {
  func then(_ f: (PosterDevice) -> Void) -> PosterDevice { f(self); return self }
}

@Suite struct CompiledCheckTests {
  static let p = Bench.playbook(when: [], then: ["the order is paid"])
  static func order(_ status: String, y: Double = 100, clock: String = "9:41") -> [UIElement] {
    numbered([part("text", clock, 20, 5), part("text", "Order", 0, y), part("text", status, 200, y), part("text", "Thanks for shopping", 0, y + 100)])
  }

  @Test func itHoldsWhenTheSameTextsHaveShiftedAndTheClockHasMovedOn() async throws {
    let b = Bench(), judge = StubJudge(passes: true); b.lanes.judge = judge
    #expect(try await b.run(on: PosterDevice(Self.order("paid")), Self.p).modelCalls == 1)
    #expect(b.memory.all.first?.reliedOn?.contains("paid") == true, "\(String(describing: b.memory.all.first?.reliedOn))")
    let r = try await b.run(on: PosterDevice(Self.order("paid", y: 130, clock: "10:07")), Self.p) { $0.expectZeroModelCalls = true }
    #expect((r.status, r.memoryHits) == (.passed, 1), r.why)
  }

  @Test func aDifferenceIsJudgedAgainAndANoFailsTheStep() async throws {
    let b = Bench(); b.lanes.judge = StubJudge(passes: true)
    _ = try await b.run(on: PosterDevice(Self.order("paid")), Self.p)
    let no = StubJudge(passes: false); b.lanes.judge = no
    let r = try await b.run(on: PosterDevice(Self.order("refused")), Self.p), s = r.steps[0]
    #expect((s.status, s.deviation, s.change?.kind, s.pendingReview) == (.failed, .assertionFailed, .regression, nil), r.why)
    #expect(no.seen.count == 1)
    #expect(s.resolvedBy?.contains("\"paid\"") == true, "\(s.resolvedBy ?? "")")
  }

  @Test func whatASentenceCouldMeanIsPartOfTheCheck() {
    func digest(_ e: [UIElement]) -> String { screen(e).claimDigest() }
    let a = [part("text", "Order 1", 0, 100), part("text", "paid", 200, 100), part("text", "Order 2", 0, 200), part("text", "pending", 200, 200)]
    var swapped = a; swapped[1].label = "pending"; swapped[3].label = "paid"
    var crossed = a; crossed[1].frame.y = 200; crossed[3].frame.y = 100        // same texts in the same order, drawn elsewhere
    var off = a; off[1].enabled = false
    for other in [swapped, crossed, off, Array(a.dropLast())] { #expect(digest(a) != digest(other)) }
    #expect(digest(a + [part("text", "Pickup at", 0, 300)]) != digest(a))
    // A time is only ignored in the status bar.
    #expect(digest(a + [part("text", "9:41", 0, 300)]) != digest(a + [part("text", "9:42", 0, 300)]))
  }
}

@Suite struct StaleMemoryTests {
  @Test func aScreenThatBecameAnotherOneIsVerifiedAgain() async throws {
    let b = Bench()
    _ = try await b.run(on: Shop.device(), Shop.p)
    #expect(b.memory.all.allSatisfy { $0.screenId != nil && $0.stale == nil && $0.seen?.targetItem != nil })
    var home = Shop.home(); home[0].label = "Corner store"
    let fails = Bench.playbook(when: ["I tap \"Cart\"", "I tap \"Checkout\""], then: ["I should see \"nope\""])
    #expect(try await b.run(on: Shop.device(home: home), fails).status == .failed)
    #expect(b.memory.all[0].stale != nil, "not verified by a failed run")
    #expect(b.memory.count == 2, "and not deleted")
    let r = try await b.run(on: Shop.device(home: home), Shop.p) { $0.expectZeroModelCalls = true }
    #expect((r.status, r.memoryHits) == (.passed, 2), r.why)
    #expect(b.memory.all.allSatisfy { $0.stale == nil })
    #expect(b.memory.all[0].screenId == AppMapStore(root: b.root, appId: "x", platform: .ios).screenId(for: screen(home)))
  }

  @Test func everyPassedStepGoesIntoTheAppMap() async throws {
    let b = Bench()
    _ = try await b.run(on: Shop.device(), Shop.p)
    let map = AppMapStore(root: b.root, appId: "org.wdiodemoapp", platform: .ios).snapshot
    #expect(Set(map.screens.map(\.name)) == ["Your cart", "Thank you"], "\(map.screens.map(\.name))")
    #expect(map.edges.map(\.label) == ["I tap \"Checkout\""])
  }

  @Test func memoryWithoutSketchesStillReplaysAndCatchesUp() async throws {
    let b = Bench()
    _ = try await b.run(on: Shop.device(), Shop.p)
    var file = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: b.memory.url)) as? [String: Any])
    file["held"] = nil
    file["entries"] = (file["entries"] as? [String: [String: Any]])?.mapValues { $0.filter { !["seen", "screenId"].contains($0.key) } }
    try JSONSerialization.data(withJSONObject: file).write(to: b.memory.url)
    #expect(b.memory.all.allSatisfy { $0.seen == nil })
    #expect(try await b.run(on: Shop.device(), Shop.p).memoryHits == 2)
    #expect(b.memory.all.allSatisfy { $0.seen != nil && $0.screenId != nil })
  }
}

@Suite struct WarmUpTests {
  actor Counter { var n = 0; func up() { n += 1 }; func wait() async -> Int { for _ in 0..<200 where n == 0 { try? await Task.sleep(nanoseconds: 5_000_000) }; return n } }
  @Test func modelsAreLoadedOnlyWhenAStepNeedsOne() async throws {
    let b = Bench(), c = Counter()
    b.lanes.warmUp = { await c.up(); throw UnderstudyError("x", "no models here") }
    b.lanes.tree = StubTree { ctx in .act([PlannedAction(kind: .tap, ref: ctx.tree.elements.first { $0.identifier == "cart" }?.ref)]) }
    #expect(try await b.run(on: Shop.device(), Shop.p).status == .passed)      // memory and pattern matching only
    #expect(await c.n == 0)
    let free = Bench.playbook(when: ["I tap the shopping trolley"], then: [])
    _ = try await b.run(on: Shop.device(), free)
    #expect(await c.wait() == 1)
  }
}
