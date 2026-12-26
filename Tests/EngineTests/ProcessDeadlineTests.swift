import Foundation
import Testing
import UnderstudyCore
@testable import DeviceKit
import Engine

@Suite struct ProcessDeadlineTests {
  @Test func engineTimeoutIsBounded() {
    let start = DispatchTime.now()
    let result = Engine.Shell.run("/bin/sh", ["-c", "trap '' TERM; exec /bin/sleep 30"], timeout: 0.1)
    #expect(result.timedOut)
    #expect(DispatchTime.now() < start + 6)
  }

  @Test(arguments: [true, false]) func deviceChildIsReaped(cancel: Bool) async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let task = Task {
      try await DeviceKit.Shell.run(["/bin/sh", "-c", "trap '' TERM; echo $$ > \"$1\"; exec /bin/sleep 30", "test", file.path],
                                    timeout: cancel ? 20 : 1)
    }
    let deadline = DispatchTime.now() + 3
    while !FileManager.default.fileExists(atPath: file.path), DispatchTime.now() < deadline {
      try await Task.sleep(nanoseconds: 25_000_000)
    }
    let pid = try #require(Int32(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
    if cancel {
      task.cancel()
      await #expect(throws: CancellationError.self) { _ = try await task.value }
    } else {
      await #expect(throws: UnderstudyError.self) { _ = try await task.value }
    }
    #expect(DispatchTime.now() < deadline + 3)
    #expect(kill(pid, 0) == -1 && errno == ESRCH)
  }
}
