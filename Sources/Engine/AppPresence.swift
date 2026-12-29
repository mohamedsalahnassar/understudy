// Is the app under test what the screen shows? After a crash the home screen can be read like any other screen, and a check
// such as "I should not see an error" holds there. So nothing is decided, done or checked on a screen that isn't the app's.
import Foundation
import UnderstudyCore

extension RunState {
  /// `seen`, or a newer screen of the app if it was only away for a moment. Throws when the app isn't there.
  func ofTheApp(_ seen: UITree) async throws -> UITree {
    guard seen.absence != nil else { return seen }
    var tree = seen, again = 0
    let end = Clock.monoMs() + timing.resolveWindowMs
    // An app that has stopped doesn't come back; one look more, in case it was just being started. One in the background may.
    while let a = tree.absence, again == 0 || (a == .inBackground && Clock.monoMs() < end) {
      try await pause()
      tree = try await snapshot()
      again += 1
    }
    if let a = tree.absence { throw away(a) }
    return tree
  }

  /// After something went wrong, or was done: has the app gone?
  func absenceNow(_ which: Set<AppAbsence> = [.notRunning, .inBackground]) async -> StepFailure? {
    guard let t = try? await currentTree(), let a = t.absence, which.contains(a) else { return nil }
    do { _ = try await ofTheApp(t); return nil } catch { return error as? StepFailure }
  }

  private func away(_ a: AppAbsence) -> StepFailure {
    switch a {
    case .notRunning: return StepFailure(deviation: .appStopped, message: "the app is no longer running (\(appId))")
    case .inBackground: return StepFailure(deviation: .appNotInFront, message: "\(appId) is running, but it is not what the screen shows")
    }
  }
}
