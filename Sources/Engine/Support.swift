// Small shared pieces: JSON coders, environment names, file-name safety, process helper.
import Foundation
import ModelKit
import UnderstudyCore

public enum EngineEnv {
  /// Prefix of every environment variable the product reads, derived from the brand ("UNDERSTUDY_").
  public static var prefix: String {
    String(Brand.cliName.uppercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }) + "_"
  }
  public static func name(_ suffix: String) -> String { prefix + suffix }
  public static func value(_ suffix: String) -> String? {
    guard let v = ProcessInfo.processInfo.environment[name(suffix)], !v.isEmpty else { return nil }
    return v
  }
}

public enum EngineJSON {
  public static func encoder(pretty: Bool = false) -> JSONEncoder {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    e.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes] : [.sortedKeys, .withoutEscapingSlashes]
    return e
  }
  public static func decoder() -> JSONDecoder {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
  }
  public static func loadResult(runDir: URL) throws -> RunResult {
    try decoder().decode(RunResult.self, from: Data(contentsOf: runDir.appendingPathComponent("result.json")))
  }
}

/// Makes a playbook id safe to use as one path component.
public func safeFileName(_ s: String) -> String {
  let mapped = String(s.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0) ? Character($0) : "_" })
  let trimmed = mapped.trimmingCharacters(in: CharacterSet(charactersIn: "."))
  return trimmed.isEmpty ? "playbook" : trimmed
}

public struct ProcessOutput: Sendable {
  public var status: Int32
  public var stdout: String
  public var stderr: String
  public var timedOut: Bool
}

public enum Shell {
  /// Runs a tool to completion (blocking the calling thread) with a hard timeout. Output goes through files, so a
  /// chatty or forking child can't dead-lock us on a full pipe.
  public static func run(_ tool: String, _ args: [String], timeout: TimeInterval = 20) -> ProcessOutput {
    let fm = FileManager.default
    let base = fm.temporaryDirectory.appendingPathComponent("proc-\(UUID().uuidString)")
    let outURL = base.appendingPathExtension("out"), errURL = base.appendingPathExtension("err")
    let attrs: [FileAttributeKey: Any] = [.posixPermissions: 0o600]
    fm.createFile(atPath: outURL.path, contents: nil, attributes: attrs)
    fm.createFile(atPath: errURL.path, contents: nil, attributes: attrs)
    defer { try? fm.removeItem(at: outURL); try? fm.removeItem(at: errURL) }
    guard let out = try? FileHandle(forWritingTo: outURL), let err = try? FileHandle(forWritingTo: errURL) else {
      return ProcessOutput(status: -1, stdout: "", stderr: "cannot create temporary files", timedOut: false)
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool.hasPrefix("/") ? tool : "/usr/bin/env")
    p.arguments = tool.hasPrefix("/") ? args : [tool] + args
    p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
    let done = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in done.signal() }
    do { try p.run() } catch {
      return ProcessOutput(status: -1, stdout: "", stderr: "\(error.localizedDescription)", timedOut: false)
    }
    var timedOut = false
    if done.wait(timeout: .now() + timeout) == .timedOut {
      timedOut = true
      if p.isRunning { p.terminate() }
      if done.wait(timeout: .now() + 2) == .timedOut, p.isRunning {
        kill(p.processIdentifier, SIGKILL)
        _ = done.wait(timeout: .now() + 2)
      }
    }
    try? out.close(); try? err.close()
    func read(_ u: URL) -> String { (try? Data(contentsOf: u)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    return ProcessOutput(status: p.isRunning ? -1 : p.terminationStatus, stdout: read(outURL), stderr: read(errURL), timedOut: timedOut)
  }
}

/// OCR off the caller's actor: Vision blocks for a while.
enum OCR {
  static func read(_ shot: Screenshot) async throws -> [OCRText] {
    // The first use after an installation makes macOS compile the recogniser; `setup` does it ahead. Say so, or it looks stuck.
    let slow = Task.detached {
      try await Task.sleep(nanoseconds: 4_000_000_000)
      FileHandle.standardError.write(Data("  macOS is preparing its text recognition. This happens once and takes up to a minute…\n".utf8))
    }
    defer { slow.cancel() }
    return try await Task.detached(priority: .userInitiated) { try OCRAnchors.recognize(shot) }.value
  }
}

extension Rect {
  /// Negative grows the rectangle.
  func insetBy(_ d: Double) -> Rect { Rect(x: x + d, y: y + d, width: width - 2 * d, height: height - 2 * d) }
}
