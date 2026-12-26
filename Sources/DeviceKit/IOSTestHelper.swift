// The helper on the iOS simulator: a small UI-test bundle of our own (companion/ios) that stays alive, tells what XCTest
// sees on the screen and does the touches and the typing. One JSON line per request over 127.0.0.1, with a token made new
// for each start. It is built once for each Xcode version, by that Xcode.
import CryptoKit
import Darwin
import Foundation
import os
import UnderstudyCore

/// What a device layer wants said in the run's output; taken once by whoever writes it.
public enum DeviceWarnings {
  private static let lock = NSLock()
  private static var pending: [String] = []
  static func add(_ s: String) {
    lock.withLock { pending.append(s) }
    Logger(subsystem: Brand.bundleIdentifier, category: "device").warning("\(s, privacy: .public)")
    FileHandle.standardError.write(Data("warning: \(s)\n".utf8))
  }
  public static func take() -> [String] { lock.withLock { defer { pending = [] }; return pending } }
}

/// The process of one simulator's reader and the calls to it.
final class IOSTestHelper: @unchecked Sendable {
  /// Building the bundle the first time takes about 20 s here; a start about 10 s.
  private static let buildTimeout = 300.0, startTimeout = 90.0

  private let udid: String
  private let allow: @Sendable () throws -> Void
  private let lock = NSLock()
  private var port: UInt16 = 0, token = ""
  private var process: Process?
  private var starting: Task<Bool, Never>?
  private var gaveUp = false
  private var why: String?
  private var inFlight = false
  private var timeouts = 0
  private var everStarted = false
  private var attached = false

  init(udid: String, allow: @escaping @Sendable () throws -> Void) { self.udid = udid; self.allow = allow }

  /// One helper for each simulator and process: a job of ten tests starts it once.
  private static let poolLock = NSLock()
  private static var pool: [String: IOSTestHelper] = [:]
  static func shared(udid: String, allow: @escaping @Sendable () throws -> Void) -> IOSTestHelper {
    poolLock.withLock {
      if let r = pool[udid], !r.lock.withLock({ r.gaveUp }) { return r }
      let r = IOSTestHelper(udid: udid, allow: allow)
      pool[udid] = r
      return r
    }
  }
  /// What went wrong when it could not be started.
  var failure: String? { lock.withLock { why } }

  private static var envPrefix: String { "\(Brand.cliName.uppercased())_" }
  static var disabled: Bool { ["0", "off"].contains(ProcessInfo.processInfo.environment[envPrefix + "BAR_READER"] ?? "") }

  private func giveUp(_ why: String) {
    lock.withLock { gaveUp = true; self.why = self.why ?? why }
    stop()
  }

  // MARK: The simulator's accessibility switch

  /// When an XCTest session ends (ours, or anyone's) it switches the simulator's accessibility off again, and an app
  /// launched after that tells no other tool what is on its screen. Writing the switches back before a launch mends it.
  static func restoreArguments(_ udid: String) -> [[String]] {
    ["ApplicationAccessibilityEnabled", "AccessibilityEnabled"].map {
      ["xcrun", "simctl", "spawn", udid, "defaults", "write", "com.apple.Accessibility", $0, "-bool", "true"]
    }
  }
  static func restoreAccessibility(_ udid: String) async {
    for argv in restoreArguments(udid) { _ = try? await Shell.run(argv, timeout: 15) }
  }

  /// Whether a session of this reader has ended since the last call: then the switches need writing back.
  func sessionEnded() -> Bool {
    lock.withLock {
      guard everStarted, process?.isRunning != true else { return false }
      everStarted = false
      return true
    }
  }

  // MARK: Start and stop

  /// True when the reader answers. `started` is set when this call started it (its app may then be in front).
  func ensureRunning() async -> (ok: Bool, started: Bool) {
    if Self.disabled { return (false, false) }
    let (task, fresh): (Task<Bool, Never>?, Bool) = lock.withLock {
      if gaveUp { return (nil, false) }
      if process?.isRunning == true || attached, starting == nil { return (nil, false) }
      if let starting { return (starting, false) }
      let t = Task { await self.start() }
      starting = t
      return (t, true)
    }
    guard let task else { return (lock.withLock { !gaveUp }, false) }
    let ok = await task.value
    lock.withLock { if fresh { starting = nil } }
    return (ok, fresh && ok)
  }

  private func start() async -> Bool {
    do { try allow() } catch { giveUp("may not be started: \(error)"); return false }
    do {
      let t0 = Clock.monoMs()
      // For work on the helper itself: use one that is already running ("port:token") instead of starting one.
      if let a = ProcessInfo.processInfo.environment[Self.envPrefix + "XCTEST_ATTACH"]?.split(separator: ":"), a.count == 2, let port = UInt16(a[0]) {
        lock.withLock { self.port = port; self.token = String(a[1]); attached = true }
        if await request(["cmd": "ping"], timeoutMs: 2_000) != nil { return true }
        throw UnderstudyError("testHelper", "nobody answers on port \(port)")
      }
      let testRun = try await build()
      try await claim()
      let port = try Self.freePort(), token = UUID().uuidString
      let log = testRun.deletingLastPathComponent().appendingPathComponent("reader.log")
      FileManager.default.createFile(atPath: log.path, contents: nil)
      let out = try FileHandle(forWritingTo: log)
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      p.arguments = ["xcodebuild", "test-without-building", "-xctestrun", testRun.path, "-destination", "id=\(udid)",
                     "-parallel-testing-enabled", "NO", "-test-timeouts-enabled", "NO", "-collect-test-diagnostics", "never"]
      var env = ProcessInfo.processInfo.environment.filter { ["PATH", "HOME", "TMPDIR", "DEVELOPER_DIR", "USER"].contains($0.key) }
      env["TEST_RUNNER_READER_PORT"] = String(port); env["TEST_RUNNER_READER_TOKEN"] = token
      env["TEST_RUNNER_READER_PARENT"] = String(getpid()); env["TEST_RUNNER_READER_IDLE_S"] = "600"
      p.environment = env
      p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = out
      // It ends by itself after ten minutes without a call: then the simulator is free for others.
      p.terminationHandler = { [weak self] ended in
        guard let self, self.lock.withLock({ self.process === ended }) else { return }
        self.unclaim()
      }
      try p.run()
      try? out.close()
      Self.killAtExit(p, udid: udid)
      lock.withLock { process = p; self.port = port; self.token = token; inFlight = false; timeouts = 0; everStarted = true }
      let end = Clock.monoMs() + Self.startTimeout * 1000
      while Clock.monoMs() < end {
        if await request(["cmd": "ping"], timeoutMs: 500) != nil {
          Logger(subsystem: Brand.bundleIdentifier, category: "device").notice("test helper ready after \(Int(Clock.monoMs() - t0)) ms")
          lock.withLock { timeouts = 0 }
          return true
        }
        if !p.isRunning { throw UnderstudyError("testHelper", "stopped while starting; see \(log.path)") }
        try await Task.sleep(nanoseconds: 100_000_000)
      }
      throw UnderstudyError("testHelper", "did not answer within \(Int(Self.startTimeout)) s; see \(log.path)")
    } catch {
      giveUp("could not be started: \((error as? UnderstudyError)?.message ?? "\(error)")")
      return false
    }
  }

  func stop() {
    let p: Process? = lock.withLock { defer { process = nil }; return process }
    if let p, p.isRunning { p.terminate() }
    unclaim()
  }

  /// Ends the helpers of this process and waits for that, so that another process can use the simulators. The next launch starts
  /// one again.
  static func releaseAll() async {
    for r in poolLock.withLock({ Array(pool.values) }) {
      let p: Process? = r.lock.withLock { defer { r.process = nil }; return r.process }
      if let p, p.isRunning {
        p.terminate()
        let end = Clock.monoMs() + 10_000
        while p.isRunning, Clock.monoMs() < end { try? await Task.sleep(nanoseconds: 50_000_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
      }
      r.unclaim()
    }
  }

  // MARK: One process for each simulator

  /// A simulator holds one test session; a second one breaks both. So the process whose helper runs there holds a lock file.
  private var claimed: Int32 = -1
  static func claimFile(_ udid: String) -> URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent(Brand.supportDirName).appendingPathComponent("ios-reader").appendingPathComponent("\(udid).lock")
  }

  /// Waits a little: a run that has just ended may still be stopping its helper.
  func claim(within ms: Double = 15_000, file: URL? = nil) async throws {
    if lock.withLock({ claimed >= 0 }) { return }
    let url = file ?? Self.claimFile(udid)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw UnderstudyError("testHelper", "cannot write \(url.path)") }
    let end = Clock.monoMs() + ms
    while flock(fd, LOCK_EX | LOCK_NB) != 0 {
      if Clock.monoMs() >= end {
        let who = (try? String(contentsOf: url, encoding: .utf8)).map { " (process \($0))" } ?? ""
        close(fd)
        throw UnderstudyError("testHelper", "another \(Brand.productName) process\(who) is using this simulator; wait for it, stop it, or use another simulator")
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    ftruncate(fd, 0)
    _ = String(getpid()).withCString { write(fd, $0, strlen($0)) }
    lock.withLock { claimed = fd }
  }
  func unclaim() {
    let fd: Int32 = lock.withLock { defer { claimed = -1 }; return claimed }
    if fd >= 0 { close(fd) }
  }

  private static let exitLock = NSLock()
  private static var children: [(process: Process, udid: String)] = []
  private static var hooked = false
  private static func killAtExit(_ p: Process, udid: String) {
    exitLock.withLock {
      children.append((p, udid))
      if !hooked {
        hooked = true
        atexit { IOSTestHelper.stopAll() }
      }
    }
  }

  /// At exit: ends the readers and leaves their simulators readable for whoever comes next.
  private static func stopAll() {
    var udids: Set<String> = []
    for c in children {
      if c.process.isRunning {
        c.process.terminate()
        if !ended(c.process, within: 10) { kill(c.process.processIdentifier, SIGKILL); _ = ended(c.process, within: 2) }
      }
      udids.insert(c.udid)
    }
    Thread.sleep(forTimeInterval: 1)       // the session's own clean-up may still be writing
    for argv in udids.flatMap(restoreArguments) {
      let p = Process()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/env"); p.arguments = argv
      p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
      if (try? p.run()) != nil, !ended(p, within: 10) { p.terminate() }
    }
  }

  /// No waitUntilExit(): it spins this thread's run loop for a notification that can already have gone by, and then an app
  /// that is quitting never ends (it kept the model server's port). Never waits longer than `seconds`.
  static func ended(_ p: Process, within seconds: Double) -> Bool {
    let end = Clock.monoMs() + seconds * 1000
    while p.isRunning {
      if Clock.monoMs() >= end { return false }
      usleep(20_000)
    }
    return true
  }

  // MARK: Build

  /// The helper's sources: in the installation, or in the repository when run from a build folder.
  static func sources() -> URL? {
    let fm = FileManager.default
    var candidates: [URL] = []
    if let p = ProcessInfo.processInfo.environment[envPrefix + "IOS_READER"] { candidates.append(URL(fileURLWithPath: p)) }
    var dir = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath().deletingLastPathComponent()
    while dir.path != "/" { candidates.append(dir.appendingPathComponent("companion/ios")); dir = dir.deletingLastPathComponent() }
    return candidates.first { fm.fileExists(atPath: $0.appendingPathComponent("TestHelper.xcodeproj").path) }
  }

  private static func folder(_ source: URL, xcode: Data) throws -> URL {
    var hash = SHA256()
    for name in ["TestHelper.xcodeproj/project.pbxproj", "Reader/ReaderTests.swift", "Host/HostApp.swift"] {
      hash.update(data: try Data(contentsOf: source.appendingPathComponent(name)))
    }
    hash.update(data: xcode)
    let key = hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent(Brand.supportDirName).appendingPathComponent("ios-reader").appendingPathComponent(key)
  }

  static func isBuilt() async -> Bool? {
    guard let source = sources() else { return nil }
    guard let v = try? await Shell.check(["xcodebuild", "-version"]).stdout, let f = try? folder(source, xcode: v) else { return false }
    return FileManager.default.fileExists(atPath: f.appendingPathComponent("built").path)
  }

  func prepare() async throws { _ = try await build() }

  /// Built once per source and Xcode version, under Application Support.
  private func build() async throws -> URL {
    guard let source = Self.sources() else { throw UnderstudyError("testHelper", "has no sources (companion/ios) in this installation") }
    let fm = FileManager.default
    let support = try Self.folder(source, xcode: try await Shell.check(["xcodebuild", "-version"]).stdout)
    let products = support.appendingPathComponent("Build/Products")
    func testRun() -> URL? {
      (try? fm.contentsOfDirectory(at: products, includingPropertiesForKeys: nil))?.first { $0.pathExtension == "xctestrun" }
    }
    if let t = testRun(), fm.fileExists(atPath: support.appendingPathComponent("built").path) { return t }
    try? fm.removeItem(at: support)
    try fm.createDirectory(at: support, withIntermediateDirectories: true)
    // A copy: xcodebuild may write next to a project, and nothing may change inside the installation.
    let copy = support.appendingPathComponent("source")
    try fm.copyItem(at: source, to: copy)
    let r = try await Shell.run(["xcodebuild", "build-for-testing", "-project", copy.appendingPathComponent("TestHelper.xcodeproj").path,
                                 "-scheme", "TestHelper", "-destination", "id=\(udid)", "-derivedDataPath", support.path],
                                timeout: Self.buildTimeout)
    guard r.status == 0, let t = testRun() else {
      try? Data((r.text + r.stderr).utf8).write(to: support.appendingPathComponent("build.log"))
      throw UnderstudyError("testHelper", "did not build; see \(support.appendingPathComponent("build.log").path)")
    }
    fm.createFile(atPath: support.appendingPathComponent("built").path, contents: nil)
    return t
  }

  // MARK: Calls

  /// Once after a start: brings the app under test back in front if the reader's own start put it behind.
  func restoreFront(_ bundle: String) async { _ = await request(["cmd": "front", "bundle": bundle], timeoutMs: 10_000) }

  /// Any command, with its answer.
  func call(_ body: [String: Any], timeoutMs: Double) async -> [String: Any]? {
    guard let d = await request(body, timeoutMs: timeoutMs) else { return nil }
    return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
  }

  private func request(_ body: [String: Any], timeoutMs: Double) async -> Data? {
    if case .reply(let d) = await send(body, timeoutMs: timeoutMs) { return d }
    return nil
  }

  private enum Sent: Sendable { case reply(Data), late, notSent }

  /// One connection per call. The reader answers one at a time, so a call waits for the one before it (a tap that is
  /// still waiting for the app to be idle, a read that was given up on), within its own deadline.
  private func send(_ body: [String: Any], timeoutMs: Double) async -> Sent {
    let ping = body["cmd"] as? String == "ping"
    let end = Clock.monoMs() + timeoutMs
    var target: (UInt16, String)?
    while target == nil {
      target = lock.withLock {
        if inFlight { return nil }
        inFlight = true
        return (port, token)
      }
      if target == nil {
        if Clock.monoMs() >= end { return .notSent }
        try? await Task.sleep(nanoseconds: 20_000_000)
      }
    }
    guard let (port, token) = target else { return .notSent }
    var body = body; body["token"] = token
    guard var line = try? JSONSerialization.data(withJSONObject: body) else { lock.withLock { inFlight = false }; return .notSent }
    line.append(0x0A)
    let out = line
    final class Once: @unchecked Sendable { var done = false }
    let once = Once()
    let result: Sent = await withCheckedContinuation { c in
      let answer: @Sendable (Sent) -> Void = { s in
        let first = self.lock.withLock { defer { once.done = true }; return !once.done }
        if first { c.resume(returning: s) }
      }
      DispatchQueue.global(qos: .userInitiated).async {
        let r = Self.exchange(port: port, line: out)
        self.lock.withLock { if self.port == port { self.inFlight = false } }
        answer(r.map(Sent.reply) ?? .notSent)
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(max(0, Int(end - Clock.monoMs())))) { answer(.late) }
    }
    if !ping {
      if case .late = result {
        if lock.withLock({ timeouts += 1; return timeouts }) >= 5 { giveUp("did not answer five times in a row") }
      } else if case .reply = result { lock.withLock { timeouts = 0 } }
    }
    return result
  }

  private static func address(_ port: UInt16) -> sockaddr_in {
    var a = sockaddr_in()
    a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    a.sin_family = sa_family_t(AF_INET)
    a.sin_port = port.bigEndian
    a.sin_addr.s_addr = inet_addr("127.0.0.1")
    return a
  }

  /// Loopback only. The socket gives up after 70 s, longer than XCTest's own wait for an idle app.
  private static func exchange(port: UInt16, line: Data) -> Data? {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var one: Int32 = 1, wait = timeval(tv_sec: 70, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
    var a = address(port)
    let connected = withUnsafePointer(to: &a) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard connected == 0, line.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == line.count else { return nil }
    var reply = Data(), buffer = [UInt8](repeating: 0, count: 65_536)
    while reply.last != 0x0A {
      let n = Darwin.read(fd, &buffer, buffer.count)
      if n <= 0 { return nil }
      reply.append(contentsOf: buffer[0..<n])
    }
    return reply
  }

  private static func freePort() throws -> UInt16 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(fd) }
    var a = address(0), length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let ok = withUnsafeMutablePointer(to: &a) { p in
      p.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0 }
    }
    guard ok else { throw UnderstudyError("testHelper", "found no free loopback port") }
    return UInt16(bigEndian: a.sin_port)
  }
}
