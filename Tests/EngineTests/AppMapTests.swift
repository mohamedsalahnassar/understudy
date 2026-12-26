import XCTest
import UnderstudyCore
@testable import Engine

private func tree(_ rows: [[String?]], platform: Platform = .ios) -> UITree {
  UITree(platform: platform, screenSize: Point(x: 402, y: 874),
         elements: rows.enumerated().map { i, r in
           UIElement(ref: "e\(i + 1)", role: r[0]!, label: r[1], identifier: r[2], value: r[3], frame: Rect(x: 0, y: 0, width: 1, height: 1))
         }, capturedAtMs: 0, captureMs: 0)
}

private func temp() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent("appmap-\(UUID().uuidString)").appendingPathComponent("work")
}

final class AppMapSignatureTests: XCTestCase {
  func testEachScreenOfTheDemoAppHasOneIdAcrossRunsAndScreensDiffer() {
    var ids: [String: Set<String>] = [:]
    for (screen, trees) in appMapFixtures {
      XCTAssertGreaterThanOrEqual(trees.count, 3, screen)
      ids[screen] = Set(trees.map { ScreenFacts(tree($0)).id })
    }
    for (screen, found) in ids { XCTAssertEqual(found.count, 1, "\(screen) has \(found.count) ids") }
    // Loading or scrolled is the same screen as loaded or unscrolled.
    XCTAssertEqual(ids["webview-loading"], ids["webview"])
    XCTAssertEqual(ids["signup-scrolled"], ids["signup"])
    let different = ["home", "login", "signup", "forms", "swipe", "drag", "webview", "success-alert", "signedup-alert"]
    XCTAssertEqual(Set(different.compactMap { ids[$0]?.first }).count, different.count)
  }

  func testTypedValuesTimesAndCountsDoNotChangeTheId() {
    let store = AppMapStore(root: temp(), appId: "a", platform: .ios)
    func screen(_ typed: String, _ count: String) -> String {
      store.screenId(for: tree([["text", "Inbox", nil, nil], ["textField", "Search", "search", typed], ["text", count, nil, nil],
                                ["cell", "Row \(count)", "row-\(count)", nil]]))
    }
    XCTAssertEqual(screen("", "3"), screen("hello", "12:45"))
  }
}

final class AppMapStoreTests: XCTestCase {
  private let home = tree([["text", "Home", nil, nil]]), login = tree([["text", "Sign in", nil, nil]]), done = tree([["text", "Done", nil, nil]])
  private let tap = PlannedAction(kind: .tap, ref: "e1", label: "Next")

  func testObserveMergesAndRoutesAndSurvivesSaving() throws {
    let root = temp()
    let store = AppMapStore(root: root, appId: "org.demo", platform: .ios)
    let shot = root.deletingLastPathComponent().appendingPathComponent("s.png")
    try FileManager.default.createDirectory(at: shot.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([1]).write(to: shot)
    for _ in 0..<2 {
      store.startTrail()
      store.observe(tree: home, screenshotPath: shot.path, after: [], label: "launch")
      store.observe(tree: login, screenshotPath: nil, after: [tap], label: "tap Next")
      store.observe(tree: done, screenshotPath: nil, after: [PlannedAction(kind: .type, label: "Password", text: "hunter2")], label: "enter hunter2")
    }
    try store.save()
    let map = AppMapStore(root: root, appId: "org.demo", platform: .ios).snapshot
    XCTAssertEqual(map.screens.map(\.visits), [2, 2, 2])
    XCTAssertEqual(map.edges.map(\.count), [2, 2])
    XCTAssertEqual(map.screens[0].screenshotPath, "work/appmap/screens/org.demo-ios/\(map.screens[0].id).png")
    XCTAssertFalse(String(decoding: try Data(contentsOf: store.url), as: UTF8.self).contains("hunter2"))
    XCTAssertNil(map.edges[0].action.ref)
    let from = try XCTUnwrap(map.screen(named: "home")), to = try XCTUnwrap(map.screen(named: "Done"))
    XCTAssertEqual(map.route(from: from.id, to: to.id)?.map(\.label), ["tap Next", "enter …"])
    XCTAssertEqual(map.route(from: from.id, to: from.id), [])
    XCTAssertNil(map.route(from: to.id, to: from.id))
    XCTAssertEqual(AppMapStore.maps(root: root).map(\.appId), ["org.demo"])
  }

  func testRelaunchIsNotAMoveAndConcurrentObservationsAreSafe() {
    let store = AppMapStore(root: temp(), appId: "a", platform: .ios)
    store.observe(tree: done, screenshotPath: nil, after: [], label: "")
    store.observe(tree: home, screenshotPath: nil, after: [PlannedAction(kind: .launch)], label: "launch")
    XCTAssertTrue(store.snapshot.edges.isEmpty)
    DispatchQueue.concurrentPerform(iterations: 200) { i in
      store.observe(tree: i % 2 == 0 ? home : login, screenshotPath: nil, after: [tap], label: "tap")
    }
    XCTAssertEqual(store.snapshot.screens.map(\.visits).reduce(0, +), 202)
  }

  /// Numbers over every tree of the demo app saved on this Mac. Skipped where there are none.
  func testReportIdsOverSavedRuns() throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let extra = ProcessInfo.processInfo.environment["APPMAP_TREES"].map { URL(fileURLWithPath: $0) }
    var found: [String: (name: String, platform: String, trees: Int, runs: Set<String>)] = [:]
    for runs in [repo.appendingPathComponent("\(Brand.workDirName)/runs"), extra].compactMap({ $0 }) {
      for run in (try? FileManager.default.contentsOfDirectory(atPath: runs.path)) ?? [] {
        let steps = runs.appendingPathComponent(run).appendingPathComponent("steps")
        for file in (try? FileManager.default.contentsOfDirectory(atPath: steps.path)) ?? [] where file.hasSuffix(".tree.json") {
          let t = try JSONDecoder().decode(UITree.self, from: Data(contentsOf: steps.appendingPathComponent(file)))
          let f = ScreenFacts(t)
          var entry = found[f.id] ?? (f.name, t.platform.rawValue, 0, [])
          entry.trees += 1
          entry.runs.insert(run)
          found[f.id] = entry
        }
      }
    }
    try XCTSkipIf(found.isEmpty, "no saved runs")
    for (id, e) in found.sorted(by: { ($0.value.platform, $0.value.name) < ($1.value.platform, $1.value.name) }) {
      print("SIG \(e.platform) \(id) \(e.name): \(e.trees) trees, \(e.runs.count) runs")
    }
  }
}
