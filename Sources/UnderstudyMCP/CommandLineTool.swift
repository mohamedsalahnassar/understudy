// Runs this product's own command line as a child process. Runs started by an agent so take exactly the path of
// `understudy run`, and nothing a run prints can end up between the protocol's messages.
import Engine
import Foundation
import UnderstudyCore

public struct CommandOutput: Sendable {
  public var status: Int32
  public var stdout: [String]
  public var stderr: String
  public init(status: Int32, stdout: [String], stderr: String) { self.status = status; self.stdout = stdout; self.stderr = stderr }
}

public struct CommandLineTool: Sendable {
  /// Arguments and a callback per line of standard output. Cancelling the task interrupts the command.
  public var run: @Sendable (_ arguments: [String], _ onLine: @escaping @Sendable (String) -> Void) async throws -> CommandOutput
  public init(run: @escaping @Sendable ([String], @escaping @Sendable (String) -> Void) async throws -> CommandOutput) { self.run = run }

  public init(executable: URL, directory: URL) {
    run = { arguments, onLine in
      let p = Process()
      p.executableURL = executable; p.arguments = arguments; p.currentDirectoryURL = directory
      let out = Pipe(), err = Pipe()
      let stop = Flag()
      p.standardInput = FileHandle.nullDevice; p.standardOutput = out; p.standardError = err
      return try await withTaskCancellationHandler {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { done in
          DispatchQueue.global(qos: .userInitiated).async {
            do { try p.run() } catch { return done.resume(throwing: error) }
            if stop.isSet { p.interrupt() }        // cancelled while it was starting
            let errors = Collected(), reading = DispatchGroup()
            DispatchQueue.global(qos: .utility).async(group: reading) { errors.set(err.fileHandleForReading.readDataToEndOfFile()) }
            var lines: [String] = [], pending = Data()
            func take(_ d: Data) { let l = String(decoding: d, as: UTF8.self); lines.append(l); onLine(l) }
            while case let d = out.fileHandleForReading.availableData, !d.isEmpty {
              pending.append(d)
              while let nl = pending.firstIndex(of: 0x0A) {
                take(Data(pending[pending.startIndex..<nl]))
                pending = Data(pending[pending.index(after: nl)...])
              }
            }
            if !pending.isEmpty { take(pending) }
            reading.wait()
            p.waitUntilExit()
            done.resume(returning: CommandOutput(status: p.terminationStatus, stdout: lines, stderr: errors.text))
          }
        }
      } onCancel: {
        // Like Ctrl-C: the run stops after its current operation and still writes its report.
        stop.set()
        guard p.isRunning else { return }
        p.interrupt()
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
      }
    }
  }

  private final class Flag: @unchecked Sendable {
    private let lock = NSLock(); private var value = false
    func set() { lock.withLock { value = true } }
    var isSet: Bool { lock.withLock { value } }
  }
  private final class Collected: @unchecked Sendable {
    private let lock = NSLock(); private var data = Data()
    func set(_ d: Data) { lock.withLock { data = d } }
    var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
  }
}
