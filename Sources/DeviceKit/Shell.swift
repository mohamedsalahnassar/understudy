import Foundation
import UnderstudyCore

/// Runs a command without blocking the cooperative pool. stdin is optional; output goes through files so large output can't deadlock.
enum Shell {
  struct Output { var status: Int32; var stdout: Data; var stderr: String
    var text: String { String(decoding: stdout, as: UTF8.self) } }

  private final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func cancel() { lock.withLock { stopped = true } }
    var isCancelled: Bool { lock.withLock { stopped } }
  }

  static func run(_ argv: [String], stdin: Data? = nil, timeout: Double = 120) async throws -> Output {
    let cancellation = Cancellation()
    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      let result: Output = try await withCheckedThrowingContinuation { cont in
        DispatchQueue.global(qos: .userInitiated).async {
          cont.resume(with: Result { try runSync(argv, stdin: stdin, timeout: timeout, cancellation: cancellation) })
        }
      }
      try Task.checkCancellation()
      return result
    } onCancel: { cancellation.cancel() }
  }

  private static func runSync(_ argv: [String], stdin: Data?, timeout: Double, cancellation: Cancellation) throws -> Output {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("devicekit-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let outURL = dir.appendingPathComponent("out"), errURL = dir.appendingPathComponent("err"), inURL = dir.appendingPathComponent("in")
    for u in [outURL, errURL] { FileManager.default.createFile(atPath: u.path, contents: nil) }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = argv
    p.standardOutput = try FileHandle(forWritingTo: outURL)
    p.standardError = try FileHandle(forWritingTo: errURL)
    if let stdin { try stdin.write(to: inURL); p.standardInput = try FileHandle(forReadingFrom: inURL) }
    else { p.standardInput = FileHandle.nullDevice }
    let done = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in done.signal() }
    if cancellation.isCancelled { throw CancellationError() }
    try p.run()
    let deadline = DispatchTime.now() + timeout
    while done.wait(timeout: min(deadline, .now() + .milliseconds(50))) == .timedOut {
      if !cancellation.isCancelled && DispatchTime.now() < deadline { continue }
      if p.isRunning { p.terminate() }
      if done.wait(timeout: .now() + 1) == .timedOut, p.isRunning {
        kill(p.processIdentifier, SIGKILL)
        _ = done.wait(timeout: .now() + 2) // Foundation reaps the child and signals via terminationHandler
      }
      if cancellation.isCancelled { throw CancellationError() }
      throw UnderstudyError("shell.timeout", "\(argv.prefix(4).joined(separator: " ")) did not finish in \(Int(timeout)) s")
    }
    return Output(status: p.terminationStatus, stdout: (try? Data(contentsOf: outURL)) ?? Data(),
                  stderr: String(decoding: (try? Data(contentsOf: errURL)) ?? Data(), as: UTF8.self))
  }

  @discardableResult
  static func check(_ argv: [String], stdin: Data? = nil, timeout: Double = 120) async throws -> Output {
    let r = try await run(argv, stdin: stdin, timeout: timeout)
    guard r.status == 0 else {
      throw UnderstudyError("shell.failed", "\(argv.joined(separator: " ")) → exit \(r.status): \(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    return r
  }
}
