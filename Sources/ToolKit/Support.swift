// Small shared helpers: JSON text, a process runner with timeout, the secret redactor.
import Foundation
import UnderstudyCore

enum JSON {
  static func parse(_ text: String) -> Any? {
    guard let d = text.data(using: .utf8) else { return nil }
    return try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed])
  }
  static func string(_ value: Any, pretty: Bool = false) -> String {
    var opts: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]
    if pretty { opts.insert(.prettyPrinted) }
    guard JSONSerialization.isValidJSONObject(value) || !(value is [Any] || value is [String: Any]),
          let d = try? JSONSerialization.data(withJSONObject: value, options: opts) else { return "null" }
    return String(decoding: d, as: UTF8.self)
  }
}

/// Replaces every resolved secret value (and its JSON-escaped, URL-encoded and base64 forms) with its reference name.
public final class SecretRedactor: @unchecked Sendable {
  private let lock = NSLock()
  private var entries: [(value: String, name: String)] = []
  public init() {}

  public func register(value: String, reference: String) {
    guard value.count >= 3 else { return }
    var forms: Set<String> = [value]
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.count >= 3 { forms.insert(trimmed) }
    for v in Array(forms) {
      if let d = try? JSONSerialization.data(withJSONObject: [v], options: [.withoutEscapingSlashes]),
         var s = String(data: d, encoding: .utf8) {
        s.removeFirst(2); s.removeLast(2)       // strip [" and "]
        forms.insert(s)
        if let d2 = try? JSONSerialization.data(withJSONObject: [v]), var s2 = String(data: d2, encoding: .utf8) {
          s2.removeFirst(2); s2.removeLast(2); forms.insert(s2)
        }
      }
      var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
      if let enc = v.addingPercentEncoding(withAllowedCharacters: allowed) { forms.insert(enc) }
      forms.insert(Data(v.utf8).base64EncodedString())
    }
    lock.lock(); defer { lock.unlock() }
    for f in forms where f.count >= 3 && !entries.contains(where: { $0.value == f }) { entries.append((f, reference)) }
    entries.sort { $0.value.count > $1.value.count }
  }

  public func redact(_ text: String) -> String {
    lock.lock(); let snapshot = entries; lock.unlock()
    var out = text
    for e in snapshot where out.contains(e.value) { out = out.replacingOccurrences(of: e.value, with: e.name) }
    return out
  }
  public func redactOptional(_ text: String?) -> String? { text.map { redact($0) } }
}

struct ProcessResult {
  var status: Int32 = -1
  var stdout = ""
  var stderr = ""
  var timedOut = false
  var launchError: String?
}

enum ProcessRunner {
  private final class Box: @unchecked Sendable {
    let lock = NSLock(); var out = Data(); var err = Data(); var timedOut = false; var done = false
    func append(_ d: Data, err isErr: Bool) {
      lock.lock(); defer { lock.unlock() }
      if isErr { if err.count < 4_000_000 { err.append(d) } } else if out.count < 4_000_000 { out.append(d) }
    }
  }

  static func run(_ executable: String, _ args: [String], stdin: Data? = nil, environment: [String: String]? = nil,
                  cwd: URL? = nil, timeout: TimeInterval = 60) async -> ProcessResult {
    await withCheckedContinuation { (cont: CheckedContinuation<ProcessResult, Never>) in
      let p = Process()
      p.executableURL = URL(fileURLWithPath: executable)
      p.arguments = args
      if let environment { p.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 } }
      p.currentDirectoryURL = cwd
      let outPipe = Pipe(), errPipe = Pipe(), inPipe = Pipe()
      p.standardOutput = outPipe; p.standardError = errPipe; p.standardInput = inPipe
      let box = Box()
      let readers = DispatchSemaphore(value: 0)
      for (pipe, isErr) in [(outPipe, false), (errPipe, true)] {
        pipe.fileHandleForReading.readabilityHandler = { h in
          let d = h.availableData
          if d.isEmpty { h.readabilityHandler = nil; readers.signal() } else { box.append(d, err: isErr) }
        }
      }
      p.terminationHandler = { proc in
        DispatchQueue.global().async {
          _ = readers.wait(timeout: .now() + 2); _ = readers.wait(timeout: .now() + 0.5)
          outPipe.fileHandleForReading.readabilityHandler = nil; errPipe.fileHandleForReading.readabilityHandler = nil
          box.lock.lock(); box.done = true
          let r = ProcessResult(status: proc.terminationStatus, stdout: String(decoding: box.out, as: UTF8.self),
                                stderr: String(decoding: box.err, as: UTF8.self), timedOut: box.timedOut)
          box.lock.unlock()
          cont.resume(returning: r)
        }
      }
      do { try p.run() } catch {
        outPipe.fileHandleForReading.readabilityHandler = nil; errPipe.fileHandleForReading.readabilityHandler = nil
        cont.resume(returning: ProcessResult(launchError: error.localizedDescription)); return
      }
      DispatchQueue.global().async {
        if let stdin { try? inPipe.fileHandleForWriting.write(contentsOf: stdin) }
        try? inPipe.fileHandleForWriting.close()
      }
      DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
        box.lock.lock(); let finished = box.done; if !finished { box.timedOut = true }; box.lock.unlock()
        guard !finished, p.isRunning else { return }
        p.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
      }
    }
  }
}

func globMatch(_ pattern: String, _ name: String) -> Bool { fnmatch(pattern, name, 0) == 0 }
