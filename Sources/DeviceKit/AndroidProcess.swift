// Has the app under test stopped? "In front" doesn't answer that on Android: after a crash the system may start the app again
// on the screen before, and another app in front can be right (a browser tab to sign in, the file picker).
import Foundation
import UnderstudyCore

struct AndroidProcess: Equatable {
  var running: Bool
  var crashed: Bool        // since the launch, also when it runs again

  /// One call to the device. `since` is the device's own clock.
  static func script(app: String, since: String) -> String {
    "pidof \(app); echo ==; logcat -b crash -d -v threadtime -T \(AndroidADBDriver.quoted(since))"
  }
  /// "12-29 08:49:04.790581161" the way logcat wants it. To the millisecond: the crash that ended the last scenario may be less
  /// than a second old, and must not count against this launch. An old Android's `date` knows no `%N`.
  static func time(_ date: String) -> String {
    let parts = date.split(separator: ".", maxSplits: 1), ms = parts.count == 2 ? parts[1].prefix(3) : ""
    return "\(parts.first ?? "").\(ms.count == 3 && ms.allSatisfy(\.isNumber) ? String(ms) : "000")"
  }
  /// Nil when this is no answer to the script: then nothing is known.
  init?(answer: String, app: String) {
    guard let cut = answer.range(of: "==\n") ?? answer.range(of: "==\r\n") else { return nil }
    running = answer[..<cut.lowerBound].contains(where: \.isNumber)
    crashed = Self.crash(of: app, in: String(answer[cut.upperBound...])) != nil
  }
  init(running: Bool, crashed: Bool) { self.running = running; self.crashed = crashed }

  /// `shown`: the apps whose windows are on screen. `home`: the launcher.
  static func absence(of app: String, shown: Set<String>, home: String?, process: AndroidProcess?) -> AppAbsence? {
    if process?.crashed == true { return .notRunning }
    if shown.isEmpty || shown.contains(app) { return nil }
    let left = home.map(shown.contains) == true || shown.isSubset(of: ["android", "com.android.systemui"])
    // Behind another app the system may end this one to save memory, and starts it again when it is needed.
    guard left else { return nil }
    return process?.running == false ? .notRunning : home.map(shown.contains) == true ? .inBackground : nil
  }

  // MARK: The crash log

  /// The lines about this app's latest crash. A process of its own (`app:remote`) can crash without the user noticing; it doesn't count.
  static func crash(of app: String, in log: String) -> [Substring]? {
    let lines = log.split(whereSeparator: \.isNewline)
    guard let mark = lines.last(where: { $0.contains("Process: \(app),") || $0.contains(">>> \(app) <<<") }), let pid = pid(mark) else { return nil }
    return lines.filter { Self.pid($0) == pid }
  }
  /// "12-29 08:31:35.514  3686  3686 E AndroidRuntime: …"
  private static func pid(_ line: Substring) -> Substring? {
    let f = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
    return f.count == 4 && f[2].allSatisfy(\.isNumber) ? f[2] : nil
  }

  private static let system = ["android.", "androidx.", "java.", "javax.", "kotlin.", "kotlinx.", "dalvik.", "libcore.", "sun.", "com.android.", "com.google.android.material."]

  /// The exception (the innermost one) and the first function that isn't the system's; for native code the signal.
  static func summary(_ crash: [Substring], app: String) -> String {
    let said = crash.map { l in l.range(of: ": ").map { l[$0.upperBound...].trimmingCharacters(in: .whitespaces) } ?? "" }
    if let at = said.firstIndex(where: { $0.hasPrefix("Process: \(app),") }) {
      let start = said.lastIndex { $0.hasPrefix("Caused by: ") } ?? at + 1
      guard start < said.count else { return "no reason given" }
      let what = said[start].replacingOccurrences(of: "Caused by: ", with: "")
      let mine = said[start...].first { l in l.hasPrefix("at ") && !system.contains { l.dropFirst(3).hasPrefix($0) } }
      return String(what.prefix(300)) + (mine.map { ", in \($0.dropFirst(3))" } ?? "")
    }
    let abort = said.first { $0.hasPrefix("Abort message: ") }, signal = said.first { $0.hasPrefix("signal ") }
    return (abort ?? signal).map { String($0.prefix(300)) } ?? "no reason given"
  }
}
