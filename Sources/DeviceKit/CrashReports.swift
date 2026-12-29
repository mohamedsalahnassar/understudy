// The report macOS writes when an app crashes in a simulator: one line of JSON about the report, then the report as JSON.
import Foundation
import UnderstudyCore

enum CrashReports {
  static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports") }

  /// The newest report of this app on this simulator since `start`. Writing one takes macOS a few seconds.
  static func newest(of app: String, device: String, since start: Date, in folder: URL = folder, waitMs: Double) async -> CrashReport? {
    let end = Clock.monoMs() + waitMs
    while true {
      if let r = find(app, device, start, folder) { return r }
      guard Clock.monoMs() < end, !Task.isCancelled else { return nil }
      try? await Task.sleep(nanoseconds: 500_000_000)
    }
  }

  private static func find(_ app: String, _ device: String, _ start: Date, _ folder: URL) -> CrashReport? {
    let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    let recent = files.compactMap { f -> (URL, Date)? in
      guard f.pathExtension == "ips", let d = try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d >= start else { return nil }
      return (f, d)
    }
    return recent.sorted { $0.1 > $1.1 }.lazy.compactMap { read($0.0, app, device) }.first
  }

  private static func read(_ file: URL, _ app: String, _ device: String) -> CrashReport? {
    guard let text = try? String(contentsOf: file, encoding: .utf8), let cut = text.firstIndex(of: "\n"),
          let head = object(text[..<cut]), head["bundleID"] as? String == app,
          let body = object(text[cut...]), (body["procPath"] as? String)?.contains(device) == true else { return nil }
    return CrashReport(summary: summary(body), text: text, fileExtension: "ips")
  }

  private static func object(_ s: Substring) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] }

  /// What the runtime said, if it did, else the signal; and the first function of the app itself on the way there.
  static func summary(_ body: [String: Any]) -> String {
    let exception = body["exception"] as? [String: Any]
    let signal = [exception?["type"], exception?["signal"]].compactMap { $0 as? String }.joined(separator: ", ")
    let said = (body["asi"] as? [String: [String]])?.values.flatMap { $0 }.first { $0.contains(":") }
    let images = body["usedImages"] as? [[String: Any]] ?? [], app = body["procName"] as? String
    let threads = body["threads"] as? [[String: Any]] ?? [], at = body["faultingThread"] as? Int ?? 0
    let frames = body["lastExceptionBacktrace"] as? [[String: Any]] ?? (threads.indices.contains(at) ? threads[at]["frames"] as? [[String: Any]] : nil) ?? []
    let mine = frames.first { f in
      guard let i = f["imageIndex"] as? Int, images.indices.contains(i), let symbol = f["symbol"] as? String else { return false }
      return images[i]["name"] as? String == app && symbol != "main"
    }
    var out = said.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300)) } ?? signal
    if out.isEmpty { out = "no reason given" }
    if let symbol = mine?["symbol"] as? String {
      let line = (mine?["sourceFile"] as? String).map { " (\($0)\((mine?["sourceLine"] as? Int).map { ":\($0)" } ?? ""))" } ?? ""
      out += ", in \(symbol)\(line)"
    }
    return out
  }
}
