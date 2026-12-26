// Frontier lane: `codex exec` signed in with the user's own ChatGPT account, one stateless call per question,
// with a JSON output schema.
// This sends the screen (tree text or screenshot) to OpenAI; it only runs under the frontier/auto policies.
import Foundation
import GovernanceKit
import UnderstudyCore

struct CodexRequest: Sendable {
  var prompt: String
  var schema: String
  var image: Data?
  var moreImages: [Data] = []
}

struct CodexProcessOutput: Sendable {
  var stdout: String
  var stderr: String
  var exitCode: Int32
}

struct CodexReply {
  var message: String
  var inputTokens: Int?
  var outputTokens: Int?
}

public final class CodexCLIProvider: Sendable {
  public static let shared = CodexCLIProvider()

  /// Runs the CLI for one request. Replaced by recorded fixtures in tests.
  typealias Transport = @Sendable (_ arguments: [String], _ request: CodexRequest) async throws -> CodexProcessOutput

  public let model: String
  public let effort: String
  private let transport: Transport

  public convenience init(model: String = "gpt-6.3-astra", effort: String = "low", executable: String? = nil,
                          timeoutSeconds: Double = 120) {
    let environment = ProcessInfo.processInfo.environment
    self.init(model: model, effort: effort) { arguments, request in
      guard let path = executable ?? Self.findExecutable(environment) else {
        throw UnderstudyError("codex", "the codex CLI was not found; install it or set \(ModelEnv.name("CODEX"))")
      }
      return try await Self.run(path, arguments, request, environment: environment, timeoutSeconds: timeoutSeconds)
    }
  }

  init(model: String = "gpt-6.3-astra", effort: String = "low", transport: @escaping Transport) {
    self.model = model
    self.effort = effort
    self.transport = transport
  }

  public var providerName: String { "codex:\(model)" }
  public var treeDecider: StepDecider { CodexTreeDecider(provider: self) }
  public var visionGrounder: VisionGrounder { CodexVisionGrounder(provider: self) }
  public var judge: AssertionJudge { CodexJudge(provider: self) }

  /// Everything but the files, which only exist once the call's scratch directory does.
  func arguments() -> [String] {
    ["exec", "--ignore-user-config", "--skip-git-repo-check", "--ephemeral", "--no-subagents",
     "--disable", "shell_tool", "--disable", "unified_exec",
     "-c", "web_search=\"disabled\"", "-c", "approval_policy=\"never\"", "-s", "read-only",
     "-m", model, "-c", "model_reasoning_effort=\"\(effort)\"", "--json"]
  }

  func ask(_ request: CodexRequest) async throws -> CodexReply {
    try Task.checkCancellation()
    return try Self.parse(try await transport(arguments(), request))
  }

  static func parse(_ out: CodexProcessOutput) throws -> CodexReply {
    var messages: [String] = [], errors: [String] = [], usage: [String: Any]?
    for line in out.stdout.split(separator: "\n") where line.hasPrefix("{") {
      guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
            let type = event["type"] as? String else { continue }
      switch type {
      case "item.completed":
        if let item = event["item"] as? [String: Any], item["type"] as? String == "agent_message",
           let text = item["text"] as? String { messages.append(text) }
      case "turn.completed": usage = event["usage"] as? [String: Any]
      case "turn.failed", "error":
        let inner = event["error"] as? [String: Any]
        errors.append((inner?["message"] as? String) ?? (event["message"] as? String) ?? String(line))
      default: break
      }
    }
    // Only failures are searched for limit wording: a successful answer may legitimately talk about limits.
    if out.exitCode != 0 || messages.isEmpty {
      let detail = (errors.joined(separator: "; ") + " " + out.stderr.suffix(400)).trimmingCharacters(in: .whitespacesAndNewlines)
      let limited = detail.range(of: #"usage.?limit|rate.?limit|quota|too many requests|\b429\b"#,
                                 options: [.regularExpression, .caseInsensitive]) != nil
      throw UnderstudyError(limited ? "codex-limit" : "codex",
                            (limited ? "the ChatGPT usage limit is reached: " : "codex exec failed (status \(out.exitCode)): ")
                            + String(detail.prefix(400)))
    }
    return CodexReply(message: messages[messages.count - 1],
                      inputTokens: usage?["input_tokens"] as? Int, outputTokens: usage?["output_tokens"] as? Int)
  }

  static func object(_ reply: CodexReply) throws -> [String: Any] {
    guard let o = try? JSONSerialization.jsonObject(with: Data(reply.message.utf8)) as? [String: Any] else {
      throw UnderstudyError("codex", "the answer was not JSON: \(reply.message.prefix(200))")
    }
    return o
  }

  func usage(_ lane: Lane, since started: Double, _ reply: CodexReply) -> ModelUsage {
    ModelUsage(provider: providerName, lane: lane, latencyMs: Clock.monoMs() - started,
               promptTokens: reply.inputTokens, outputTokens: reply.outputTokens)
  }

  // MARK: - The real process

  static func searchPath(_ environment: [String: String]) -> [String] {
    let home = environment["HOME"] ?? FileManager.default.homeDirectoryForCurrentUser.path
    // An app launched with `open` gets a minimal PATH, so the usual install places are added.
    return (environment["PATH"] ?? "").split(separator: ":").map(String.init)
      + ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
  }

  static func findExecutable(_ environment: [String: String]) -> String? {
    if let p = ModelEnv.value("CODEX", in: environment) { return p }
    return searchPath(environment).filter { $0.hasPrefix("/") }.map { $0 + "/codex" }
      .first { FileManager.default.isExecutableFile(atPath: $0) }
  }

  static func run(_ executable: String, _ arguments: [String], _ request: CodexRequest,
                  environment: [String: String], timeoutSeconds: Double) async throws -> CodexProcessOutput {
    try Egress.require(.process, "codex", component: "ModelKit.CodexCLIProvider")   // org policy lock, before anything is written
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("codex-\(UUID().uuidString)")
    let work = dir.appendingPathComponent("empty")      // the agent's working directory holds nothing
    try fm.createDirectory(at: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: dir) }

    let schema = dir.appendingPathComponent("schema.json")
    try Data(request.schema.utf8).write(to: schema)
    var args = arguments + ["-C", work.path, "--output-schema", schema.path]
    for (n, image) in ((request.image.map { [$0] } ?? []) + request.moreImages).enumerated() {
      let file = dir.appendingPathComponent(n == 0 ? "screen.png" : "screen\(n + 1).png")
      try image.write(to: file)
      args += ["-i", file.path]
    }
    args.append("-")   // the prompt comes on stdin

    // Files instead of pipes: nothing can block on a full buffer.
    func file(_ name: String, _ contents: Data = Data()) throws -> URL {
      let url = dir.appendingPathComponent(name)
      try contents.write(to: url)
      return url
    }
    let input = try file("prompt.txt", Data(request.prompt.utf8))
    let out = try file("stdout.jsonl"), err = try file("stderr.txt")

    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = args
    process.currentDirectoryURL = work
    var env = ModelEnv.child(environment)
    env["PATH"] = searchPath(environment).joined(separator: ":")
    process.environment = env
    let handles = (try FileHandle(forReadingFrom: input), try FileHandle(forWritingTo: out), try FileHandle(forWritingTo: err))
    process.standardInput = handles.0
    process.standardOutput = handles.1
    process.standardError = handles.2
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
        throw UnderstudyError("codex-timeout", "codex exec took more than \(Int(timeoutSeconds)) s")
      }
      try? await Task.sleep(nanoseconds: 50_000_000)
    }
    // No waitUntilExit(): it spins this thread's run loop for a termination notification that can already have
    // been delivered, and then never returns (seen 2026-12-20 on the 7th call of a frontier run). isRunning is false.
    return CodexProcessOutput(stdout: String(decoding: (try? Data(contentsOf: out)) ?? Data(), as: UTF8.self),
                              stderr: String(decoding: (try? Data(contentsOf: err)) ?? Data(), as: UTF8.self),
                              exitCode: process.terminationStatus)
  }
}

private let preamble = "Answer directly. Do not use tools or run commands. "

// MARK: - Lanes

struct CodexTreeDecider: StepDecider {
  let provider: CodexCLIProvider
  var name: String { provider.providerName }

  static let schema = """
    {"type":"object","properties":{"intent":{"type":"string","enum":["act","assert","none"]},\
    "actions":{"type":"array","items":{"type":"object","properties":{\
    "type":{"type":"string","enum":["tap","type","clear","scroll","swipe","back"]},\
    "ref":{"type":"string"},"text":{"type":"string"}},"required":["type","ref","text"],"additionalProperties":false}}},\
    "required":["intent","actions"],"additionalProperties":false}
    """

  static func prompt(_ ctx: StepContext) -> String {
    var p = preamble + "Screen elements:\n\(ctx.tree.compactText())\n"
    if let notes = ctx.meta.notes, !notes.isEmpty { p += "Notes about the app: \(notes.prefix(3000))\n" }
    if !ctx.meta.data.isEmpty {
      p += "Test data: " + ctx.meta.data.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ") + "\n"
    }
    if !ctx.history.isEmpty { p += "Earlier steps: \(ctx.history.suffix(6).joined(separator: "; "))\n" }
    p += """
      Current step of a UI test: "\(ctx.step.text)"
      What does it mean on this screen? intent "act": the step asks the tester to do something; list the actions in \
      order, each with a ref from the list above, using only elements that are on the screen now. intent "assert": it \
      only checks something (no actions). intent "none": it cannot be done on this screen (no actions). \
      Action types: tap, type (text = exactly what to type; keep any ${name} placeholder as it is), clear, \
      scroll or swipe (text = up, down, left or right), back. Use "" for unused fields. Reply ONLY JSON.
      """
    return p
  }

  static func intent(_ answer: [String: Any], _ ctx: StepContext) -> StepIntent {
    switch answer["intent"] as? String {
    case "assert": return .assert(Assertion(kind: .freeform, statement: ctx.step.text))
    case "act": break
    default: return .unsupported(reason: "the step cannot be done on this screen")
    }
    var actions: [PlannedAction] = []
    for item in answer["actions"] as? [[String: Any]] ?? [] {
      let type = item["type"] as? String ?? "", text = item["text"] as? String ?? ""
      var ref = item["ref"] as? String ?? ""
      if ref.hasPrefix("@") { ref.removeFirst() }
      let element = ctx.tree.element(ref)
      switch type {
      case "tap", "type", "clear":
        guard let e = element else { return .unsupported(reason: "the model named an element that is not on screen") }
        let kind: PlannedAction.Kind = type == "tap" ? .tap : (type == "type" ? .type : .clear)
        actions.append(PlannedAction(kind: kind, ref: e.ref, identifier: e.identifier, label: e.label,
                                     text: kind == .type ? text : nil))
      case "scroll", "swipe":
        let direction = text.lowercased()
        guard ["up", "down", "left", "right"].contains(direction) else { return .unsupported(reason: "no scroll direction") }
        actions.append(PlannedAction(kind: type == "scroll" ? .scroll : .swipe, ref: element?.ref, text: direction))
      case "back": actions.append(PlannedAction(kind: .pressKey, text: "back"))
      default: return .unsupported(reason: "unknown action \(type)")
      }
    }
    return actions.isEmpty ? .unsupported(reason: "the model proposed no action") : .act(actions)
  }

  func decide(_ ctx: StepContext) async throws -> (StepIntent, ModelUsage) {
    let started = Clock.monoMs()
    let reply = try await provider.ask(CodexRequest(prompt: Self.prompt(ctx), schema: Self.schema))
    let answer = try CodexCLIProvider.object(reply)
    return (Self.intent(answer, ctx), provider.usage(.tree, since: started, reply))
  }
}

struct CodexVisionGrounder: VisionGrounder {
  let provider: CodexCLIProvider
  var name: String { provider.providerName }

  static let schema = """
    {"type":"object","properties":{"x":{"type":"integer"},"y":{"type":"integer"}},"required":["x","y"],"additionalProperties":false}
    """

  func ground(instruction: String, screenshot: Screenshot, screenSize: Point) async throws -> (Point?, ModelUsage) {
    let prompt = preamble + "This is a phone screenshot. Return ONLY JSON {\"x\":int,\"y\":int} with the click point "
      + "for this UI test step: \"\(instruction)\", using coordinates normalized to 0–1000 on each axis, x left to "
      + "right and y top to bottom from the top left. If the target is not visible, return -1 for both."
    let started = Clock.monoMs()
    let reply = try await provider.ask(CodexRequest(prompt: prompt, schema: Self.schema, image: screenshot.png))
    let answer = try CodexCLIProvider.object(reply)
    let usage = provider.usage(.vision, since: started, reply)
    guard let x = (answer["x"] as? NSNumber)?.doubleValue, let y = (answer["y"] as? NSNumber)?.doubleValue,
          (0...1000).contains(x), (0...1000).contains(y) else { return (nil, usage) }
    let point = devicePoint(x: x / 1000 * Double(screenshot.pixelWidth), y: y / 1000 * Double(screenshot.pixelHeight),
                            screenshot, screenSize)
    return (point, usage)
  }
}

struct CodexJudge: AssertionJudge {
  let provider: CodexCLIProvider
  var name: String { provider.providerName }

  static let schema = """
    {"type":"object","properties":{"verdict":{"type":"boolean"},"reason":{"type":"string"}},"required":["verdict","reason"],"additionalProperties":false}
    """

  func judge(_ assertion: Assertion, tree: UITree, screenshot: Screenshot?) async throws -> (Verdict, ModelUsage) {
    var prompt = preamble
    if screenshot != nil {
      prompt += "Assess this claim using only the phone screenshot. "
    } else {
      prompt += "Assess this claim using only these elements of a phone screen:\n\(tree.compactText())\n"
    }
    prompt += "A tap means its immediate effect. Return a boolean verdict (true if the claim holds) and a brief reason "
      + "citing visible evidence. Claim: \(assertion.statement)"
    let started = Clock.monoMs()
    let reply = try await provider.ask(CodexRequest(prompt: prompt, schema: Self.schema, image: screenshot?.png))
    let answer = try CodexCLIProvider.object(reply)
    guard let verdict = answer["verdict"] as? Bool else { throw UnderstudyError("codex", "the judge answer has no verdict") }
    return (Verdict(passed: verdict, reason: answer["reason"] as? String ?? ""), provider.usage(.judge, since: started, reply))
  }
}
