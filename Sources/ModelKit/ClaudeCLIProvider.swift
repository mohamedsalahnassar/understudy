// Optional frontier judge: `claude -p` signed in with the user's own account, one stateless call per claim, no tools.
// This sends the screenshot to Anthropic; like Codex it only
// runs under the frontier/auto policies, and only when the CLI is installed.
import Foundation
import GovernanceKit
import UnderstudyCore

public struct ClaudeCLIJudge: AssertionJudge {
  /// Runs the CLI once and returns its standard output. Replaced by recorded output in tests.
  typealias Transport = @Sendable (_ arguments: [String], _ stdin: Data) async throws -> CodexProcessOutput

  public static let model = "claude-haiku-5-5"
  let transport: Transport
  public var name: String { "claude:\(Self.model)" }

  /// Nil when no `claude` CLI is installed.
  public static func installed(environment: [String: String] = ProcessInfo.processInfo.environment) -> ClaudeCLIJudge? {
    let path = ModelEnv.value("CLAUDE", in: environment)
      ?? CodexCLIProvider.searchPath(environment).filter { $0.hasPrefix("/") }.map { $0 + "/claude" }
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    guard let path else { return nil }
    return ClaudeCLIJudge { arguments, stdin in
      try await run(path, arguments, stdin, environment: environment, timeoutSeconds: 120)
    }
  }

  static let arguments = ["-p", "--model", model, "--effort", "medium", "--no-session-persistence", "--no-chrome", "--safe-mode",
                          "--disable-slash-commands", "--strict-mcp-config", "--tools", "", "--input-format", "stream-json",
                          "--output-format", "stream-json", "--verbose"]

  public func judge(_ assertion: Assertion, tree: UITree, screenshot: Screenshot?) async throws -> (Verdict, ModelUsage) {
    var prompt = "Answer directly. Do not use tools or run commands. "
    prompt += screenshot == nil ? "Assess this claim using only these elements of a phone screen:\n\(tree.compactText())\n"
      : "Assess this claim using only the phone screenshot. "
    prompt += "A tap means its immediate effect. Return ONLY JSON {\"verdict\":bool,\"reason\":string}: verdict true if "
      + "the claim holds, and a brief reason citing visible evidence. Claim: \(assertion.statement)"
    var content: [[String: Any]] = []
    if let shot = screenshot {
      content.append(["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": shot.png.base64EncodedString()]])
    }
    content.append(["type": "text", "text": prompt])
    var line = try JSONSerialization.data(withJSONObject: ["type": "user", "message": ["role": "user", "content": content],
                                                         "parent_tool_use_id": NSNull(), "session_id": "judge"] as [String: Any])
    line.append(0x0A)
    let started = Clock.monoMs()
    try Task.checkCancellation()
    let (verdict, input, output) = try Self.parse(try await transport(Self.arguments, line))
    return (verdict, ModelUsage(provider: name, lane: .judge, latencyMs: Clock.monoMs() - started, promptTokens: input, outputTokens: output))
  }

  static func parse(_ out: CodexProcessOutput) throws -> (Verdict, Int?, Int?) {
    let events = out.stdout.split(separator: "\n").compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
    let result = events.last { $0["type"] as? String == "result" }
    guard out.exitCode == 0, let result, result["is_error"] as? Bool != true, let text = result["result"] as? String else {
      let detail = String(((result?["result"] as? String ?? "") + " " + out.stderr.suffix(300)).prefix(400))
      throw UnderstudyError("claude", "claude -p failed (status \(out.exitCode)): \(detail.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
    guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
          let answer = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [String: Any],
          let passed = answer["verdict"] as? Bool else { throw UnderstudyError("claude", "the judge answer has no verdict: \(text.prefix(200))") }
    let usage = result["usage"] as? [String: Any]
    return (Verdict(passed: passed, reason: answer["reason"] as? String ?? ""), usage?["input_tokens"] as? Int, usage?["output_tokens"] as? Int)
  }

  static func run(_ executable: String, _ arguments: [String], _ stdin: Data, environment: [String: String],
                  timeoutSeconds: Double) async throws -> CodexProcessOutput {
    try Egress.require(.process, "claude", component: "ModelKit.ClaudeCLIJudge")    // org policy lock
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("claude-\(UUID().uuidString)")
    let work = dir.appendingPathComponent("empty")      // the agent's working directory holds nothing
    try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: dir) }

    // Files instead of pipes: nothing can block on a full buffer.
    let input = dir.appendingPathComponent("stdin.jsonl"), out = dir.appendingPathComponent("stdout.jsonl"), err = dir.appendingPathComponent("stderr.txt")
    try stdin.write(to: input); try Data().write(to: out); try Data().write(to: err)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = work
    var env = ModelEnv.child(environment)
    env["PATH"] = CodexCLIProvider.searchPath(environment).joined(separator: ":")
    env["DISABLE_PROMPT_CACHING"] = "1"     // every call stands alone: writing a cache nobody reads doubles its price
    process.environment = env
    let handles = (try FileHandle(forReadingFrom: input), try FileHandle(forWritingTo: out), try FileHandle(forWritingTo: err))
    process.standardInput = handles.0; process.standardOutput = handles.1; process.standardError = handles.2
    defer { try? handles.0.close(); try? handles.1.close(); try? handles.2.close() }

    try Task.checkCancellation()
    try process.run()
    let deadline = Clock.monoMs() + timeoutSeconds * 1000
    while process.isRunning {
      if Task.isCancelled || Clock.monoMs() > deadline {
        process.terminate()
        try? await Task.detached { try await Task.sleep(nanoseconds: 2_000_000_000) }.value
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        try Task.checkCancellation()
        throw UnderstudyError("claude-timeout", "claude -p took more than \(Int(timeoutSeconds)) s")
      }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    return CodexProcessOutput(stdout: String(decoding: (try? Data(contentsOf: out)) ?? Data(), as: UTF8.self),
                              stderr: String(decoding: (try? Data(contentsOf: err)) ?? Data(), as: UTF8.self),
                              exitCode: process.terminationStatus)
  }
}
