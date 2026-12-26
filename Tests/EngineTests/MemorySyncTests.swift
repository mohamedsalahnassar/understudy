import XCTest
import UnderstudyCore
@testable import Engine

/// Scratch folders and a few builders shared by the MemorySync tests.
class MemorySyncCase: XCTestCase {
  var scratch: URL!
  override func setUpWithError() throws {
    scratch = FileManager.default.temporaryDirectory.appendingPathComponent("t29-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try? FileManager.default.removeItem(at: scratch) }

  func folder(_ name: String) -> URL {
    let u = scratch.appendingPathComponent(name)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
  }
  func key(_ step: String, playbook: String = "pb", scenario: String = "S", signature: String = "sig") -> MemoryKey {
    MemoryKey(playbookId: playbook, platform: .ios, scenario: scenario, keyword: .when, step: step, signature: signature)
  }
  func learnTap(_ work: URL, step: String = "I tap \"Go\"", label: String = "Go", playbook: String = "pb") throws {
    let m = DecisionMemory(root: work.appendingPathComponent("memory"), playbookId: playbook)
    try m.record(key(step, playbook: playbook), actions: [StoredAction(kind: .tap, locator: Locator(identifier: "go", label: label, role: "button"))], lane: .heuristic)
  }
  func allFiles(_ dir: URL) -> [String] {
    let base = dir.resolvingSymlinksInPath().path
    let e = FileManager.default.enumerator(at: dir.resolvingSymlinksInPath(), includingPropertiesForKeys: [.isRegularFileKey])
    return (e?.compactMap { ($0 as? URL) }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
      .map { $0.resolvingSymlinksInPath().path }.filter { !$0.contains("/.git/") }.map { String($0.dropFirst(base.count + 1)) } ?? []).sorted()
  }
  func contents(_ dir: URL) -> [String: Data] {
    Dictionary(uniqueKeysWithValues: allFiles(dir).map { ($0, (try? Data(contentsOf: dir.appendingPathComponent($0))) ?? Data()) })
  }
  func memory(_ work: URL, _ playbook: String = "pb") -> DecisionMemory { DecisionMemory(root: work.appendingPathComponent("memory"), playbookId: playbook) }
}

final class MemorySyncTests: MemorySyncCase {
  let noEnv = ShareScrubber(environment: [:])

  func testExportIsOneFilePerEntryAndDeterministic() throws {
    let work = folder("a")
    try learnTap(work, step: "I tap \"Go\"")
    try learnTap(work, step: "I tap \"Stop\"", label: "Stop")
    let one = folder("x1"), two = folder("x2")
    let r = try MemorySync.export(workDir: work, to: one, scrubber: noEnv)
    // A second export, later and into another folder, is byte for byte the same; into the same folder it changes nothing.
    try MemorySync.export(workDir: work, to: two, scrubber: noEnv)
    let again = try MemorySync.export(workDir: work, to: one, scrubber: noEnv)
    XCTAssertEqual(r.written, 2)
    XCTAssertEqual(again.written, 0); XCTAssertEqual(again.unchanged, 2)
    XCTAssertEqual(contents(one), contents(two))
    XCTAssertEqual(allFiles(one).count, 2)
    XCTAssertTrue(allFiles(one).allSatisfy { $0.hasPrefix("memory/pb/") && $0.hasSuffix(".json") })
    let text = String(decoding: contents(one).values.first!, as: UTF8.self)
    XCTAssertTrue(text.hasSuffix("}\n"))
    // Only the day, never a time: the file must not change from one run to the next.
    XCTAssertNotNil(text.range(of: #""lastSeen" : "\d{4}-\d{2}-\d{2}""#, options: .regularExpression))
    XCTAssertNil(text.range(of: #"\d{2}:\d{2}:\d{2}"#, options: .regularExpression))
    XCTAssertFalse(text.contains("createdAt")); XCTAssertFalse(text.contains("hits"))
  }

  func testNothingSecretIsExported() throws {
    let token = "tok_live_Zx9Qw81LmN04vB", password = "Hunter2-Passw0rd!", viaEnv = "env-held-value-4711"
    let work = folder("leak")
    let m = memory(work)
    // Typed text: a password typed into a field.
    try m.record(key("I enter the password"), actions: [StoredAction(kind: .type, locator: Locator(identifier: "pw", role: "secureTextField"), text: password)], lane: .heuristic)
    // A deep link with a session token in its query and a user name with a password in it.
    try m.record(key("I open the link"), actions: [StoredAction(kind: .launch, text: "shop://orders?id=7&token=\(token)&lang=en")], lane: .heuristic)
    // A label that shows a secret value the app printed; a value from an environment variable.
    try m.record(key("I tap the banner"), actions: [StoredAction(kind: .tap, locator: Locator(label: "Welcome \(password)", role: "button"))], lane: .heuristic)
    try m.record(key("I check the banner"), assertion: Assertion(kind: .textContains, target: "banner", expected: "code \(viaEnv)", statement: "I should see code \(viaEnv)"), lane: .heuristic)
    // A shared entry that is fine: data by reference, not by value.
    try m.record(key("I enter the email"), actions: [StoredAction(kind: .type, locator: Locator(identifier: "email", role: "textField"), text: "${email}")], lane: .heuristic)
    // The App Map: a move whose label has the token.
    let store = AppMapStore(root: work, appId: "dev.shop", platform: .ios)
    store.save2(token: token)

    let out = folder("share")
    let scrub = ShareScrubber(secretValues: [password], environment: ["SHOP_API_TOKEN": viaEnv, "HOME": "/Users/x"])
    let r = try MemorySync.export(workDir: work, to: out, scrubber: scrub)
    XCTAssertEqual(r.skippedTypedText, 1)
    XCTAssertGreaterThanOrEqual(r.masked, 3)
    let all = contents(out).values.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
    for secret in [token, password, viaEnv] { XCTAssertFalse(all.contains(secret), "\(secret) leaked") }
    XCTAssertTrue(all.contains("${email}"))
    XCTAssertTrue(all.contains("[redacted]"))
    // The base64 and URL-encoded forms of a registered value go too.
    let enc = ShareScrubber(secretValues: [password], environment: [:])
    XCTAssertFalse(enc.clean(Data(password.utf8).base64EncodedString()).contains(Data(password.utf8).base64EncodedString()))
    XCTAssertFalse(enc.clean("p=" + password.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~")))!).contains("Hunter2"))
  }

  func testMergeRuleNewerLastSeenWinsTieKeepsLocal() throws {
    let work = folder("local")
    try learnTap(work, label: "Go")                       // learned today
    let today = MemorySync.day(Date())
    let k = key("I tap \"Go\"")
    func shared(label: String, day: String) -> SharedMemoryEntry {
      SharedMemoryEntry(format: 1, playbookId: "pb", platform: .ios, scenario: "S", keyword: .when, step: "I tap \"Go\"", signature: "sig",
                        actions: [StoredAction(kind: .tap, locator: Locator(identifier: "go", label: label, role: "button"))],
                        assertion: nil, learnedFrom: .heuristic, screenId: nil, lastSeen: day)
    }
    func place(_ e: SharedMemoryEntry, in dir: URL) throws {
      let f = dir.appendingPathComponent("memory/pb/\(k.id).json")
      try FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
      try EngineJSON.encoder(pretty: true).encode(e).write(to: f)
    }
    func label() -> String? { memory(work).all.first?.actions?.first?.locator?.label }

    let older = folder("older"), same = folder("same"), newer = folder("newer")
    try place(shared(label: "Older", day: "2020-01-01"), in: older)
    try place(shared(label: "Same", day: today), in: same)
    try place(shared(label: "Newer", day: "2999-01-01"), in: newer)
    XCTAssertEqual(try MemorySync.importShared(from: older, workDir: work).kept, 1); XCTAssertEqual(label(), "Go")
    XCTAssertEqual(try MemorySync.importShared(from: same, workDir: work).kept, 1); XCTAssertEqual(label(), "Go")
    let r = try MemorySync.importShared(from: newer, workDir: work)
    XCTAssertEqual(r.replaced, 1); XCTAssertEqual(label(), "Newer")
    // What was adopted is not "newer than itself": exporting it again gives the same day, so two copies settle.
    let back = folder("back")
    try MemorySync.export(workDir: work, to: back, scrubber: noEnv)
    XCTAssertEqual(try EngineJSON.decoder().decode(SharedMemoryEntry.self, from: Data(contentsOf: back.appendingPathComponent("memory/pb/\(k.id).json"))).lastSeen, "2999-01-01")
    XCTAssertTrue(MemorySync.incomingWins(localSeen: "2026-12-20", incomingSeen: "2026-12-21"))
    XCTAssertFalse(MemorySync.incomingWins(localSeen: "2026-12-21", incomingSeen: "2026-12-21"))
  }

  func testExportKeepsNewerFileAlreadyInFolder() throws {
    let work = folder("local")
    try learnTap(work, label: "Mine")
    let dir = folder("share")
    try MemorySync.export(workDir: work, to: dir, scrubber: noEnv)
    let f = allFiles(dir)[0], url = dir.appendingPathComponent(f)
    var e = try EngineJSON.decoder().decode(SharedMemoryEntry.self, from: Data(contentsOf: url))
    e.lastSeen = "2999-01-01"; e.actions?[0].locator?.label = "Theirs"
    try EngineJSON.encoder(pretty: true).encode(e).write(to: url)
    let r = try MemorySync.export(workDir: work, to: dir, scrubber: noEnv)
    XCTAssertEqual(r.keptNewer, 1)
    XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("Theirs"))
  }

  func testImportRefusesWhatCouldNotHaveBeenExported() throws {
    let dir = folder("share"), work = folder("local")
    let k = key("I tap \"Go\"")
    let typed = SharedMemoryEntry(format: 1, playbookId: "pb", platform: .ios, scenario: "S", keyword: .when, step: "I tap \"Go\"", signature: "sig",
                                  actions: [StoredAction(kind: .type, text: "Hunter2-Passw0rd!")], assertion: nil, learnedFrom: .heuristic, screenId: nil, lastSeen: "2999-01-01")
    let f = dir.appendingPathComponent("memory/pb")
    try FileManager.default.createDirectory(at: f, withIntermediateDirectories: true)
    try EngineJSON.encoder(pretty: true).encode(typed).write(to: f.appendingPathComponent("\(k.id).json"))           // typed text
    try EngineJSON.encoder(pretty: true).encode(typed).write(to: f.appendingPathComponent("../pb/wrong-name.json"))   // name != key
    try Data("not json".utf8).write(to: f.appendingPathComponent("junk.json"))
    let r = try MemorySync.importShared(from: dir, workDir: work)
    XCTAssertEqual(r.added, 0); XCTAssertEqual(r.invalid.count, 3)
    XCTAssertEqual(memory(work).count, 0)
  }

  func testRoundTripBetweenTwoPeople() throws {
    let a = folder("a"), b = folder("b"), share = folder("share")
    try learnTap(a)
    let m = memory(a)
    try m.record(key("I should see \"Home\""), assertion: Assertion(kind: .visible, target: "Home", statement: "I should see \"Home\""), lane: .heuristic)
    let store = AppMapStore(root: a, appId: "dev.shop", platform: .ios)
    store.save2(token: "nothing-secret")
    try MemorySync.export(workDir: a, to: share, scrubber: noEnv)
    let r = try MemorySync.importShared(from: share, workDir: b)
    XCTAssertEqual(r.added, 2); XCTAssertTrue(r.invalid.isEmpty)
    XCTAssertEqual(memory(b).all.compactMap(\.actions).first?.first?.locator?.identifier, "go")
    XCTAssertNotNil(memory(b).all.first { $0.assertion != nil })
    let map = AppMapStore.maps(root: b)
    XCTAssertEqual(map.first?.screens.count, 2); XCTAssertEqual(map.first?.edges.count, 1)
    XCTAssertNil(map.first?.edges.first?.action.text)
    // Importing it again changes nothing.
    XCTAssertEqual(try MemorySync.importShared(from: share, workDir: b).added, 0)
  }
}

extension AppMapStore {
  /// Two screens and one move whose label carries `token`, the way a label built from a deep link would.
  func save2(token: String) {
    let t1 = UITree(platform: .ios, screenSize: Point(x: 100, y: 200), elements: [UIElement(ref: "e1", role: "text", label: "Home", frame: Rect(x: 0, y: 20, width: 50, height: 10))], capturedAtMs: 0, captureMs: 0)
    let t2 = UITree(platform: .ios, screenSize: Point(x: 100, y: 200), elements: [UIElement(ref: "e1", role: "text", label: "Orders", frame: Rect(x: 0, y: 20, width: 50, height: 10))], capturedAtMs: 0, captureMs: 0)
    observe(tree: t1, screenshotPath: nil, after: [], label: "launch")
    observe(tree: t2, screenshotPath: nil, after: [PlannedAction(kind: .tap, identifier: "orders", label: "Orders")], label: "open shop://orders?token=\(token)")
    try? save()
  }
}
