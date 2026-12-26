// The `git` CLI, for sync and review export. Hooks are off and nothing may prompt, so a script never hangs.
import Foundation
import UnderstudyCore

struct Git {
  let dir: URL?
  var timeout: TimeInterval = 120

  @discardableResult
  func run(_ args: [String], allowFailure: Bool = false) throws -> String {
    var full = ["-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false", "-c", "credential.interactive=never"]
    if let dir { full += ["-C", dir.path] }
    full += args
    let out = Shell.run("git", full, timeout: timeout)
    if out.status != 0 && !allowFailure {
      let why = (out.stderr.isEmpty ? out.stdout : out.stderr).trimmingCharacters(in: .whitespacesAndNewlines)
      throw UnderstudyError("git", "git \(args.prefix(2).joined(separator: " ")) failed: \(why.isEmpty ? "exit \(out.status)" : why)")
    }
    return out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  }
  func succeeds(_ args: [String]) -> Bool {
    var full = ["-c", "core.hooksPath=/dev/null"]
    if let dir { full += ["-C", dir.path] }
    return Shell.run("git", full + args, timeout: timeout).status == 0
  }

  /// `-c user.name/user.email` only if git has no identity, so a commit never fails on a fresh machine.
  var identity: [String] {
    let has = { (k: String) in !((try? self.run(["config", "--get", k], allowFailure: true)) ?? "").isEmpty }
    var out: [String] = []
    if !has("user.name") { out += ["-c", "user.name=\(Brand.productName)"] }
    if !has("user.email") { out += ["-c", "user.email=\(Brand.cliName)@localhost"] }
    return out
  }
  func commit(_ message: String, paths: [String]? = nil) throws {
    var args = identity + ["commit", "-q", "-m", message]
    if let paths { args += ["--"] + paths }
    try run(args)
  }
}
