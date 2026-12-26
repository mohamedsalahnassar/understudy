import Foundation
import Testing
import UnderstudyCore
@testable import ModelKit

/// The JSONL events `codex exec --json` prints.
private func fixture(_ answer: String) -> CodexProcessOutput {
  let text = String(decoding: try! JSONSerialization.data(withJSONObject: answer, options: .fragmentsAllowed), as: UTF8.self)
  return CodexProcessOutput(stdout: """
    {"type":"thread.started","thread_id":"t"}
    {"type":"turn.started"}
    {"type":"item.completed","item":{"id":"item_0","type":"agent_message","text":\(text)}}
    {"type":"turn.completed","usage":{"input_tokens":11104,"cached_input_tokens":0,"output_tokens":17}}

    """, stderr: "", exitCode: 0)
}

private final class Recorder: @unchecked Sendable {
  var arguments: [String] = []
  var request: CodexRequest?
}

private func provider(_ output: CodexProcessOutput, _ recorder: Recorder = Recorder()) -> CodexCLIProvider {
  CodexCLIProvider { arguments, request in
    recorder.arguments = arguments
    recorder.request = request
    return output
  }
}

private func context(_ text: String) -> StepContext {
  StepContext(step: PlaybookStep(keyword: .when, effectiveKeyword: .when, text: text, line: 1), scenario: "s",
              meta: PlaybookMeta(id: "p", data: ["password": "${password}"], notes: "be careful"), tree: loginScreen)
}

private let shot = Screenshot(png: Data([9]), pixelWidth: 1206, pixelHeight: 2622, scale: 3, captureMs: 1)
private let screen = Point(x: 402, y: 874)

@Suite struct CodexTests {
  @Test func decidesSeveralActionsInOrder() async throws {
    let recorder = Recorder()
    let answer = #"{"intent":"act","actions":[{"type":"type","ref":"@e7","text":"test@webdriver.io"},{"type":"type","ref":"e8","text":"${password}"},{"type":"tap","ref":"@e9","text":""}]}"#
    let (intent, usage) = try await provider(fixture(answer), recorder).treeDecider.decide(context("I log in"))
    guard case let .act(actions) = intent else { Issue.record("expected actions, got \(intent)"); return }
    #expect(actions.map(\.kind) == [.type, .type, .tap])
    #expect(actions.map(\.ref) == ["e7", "e8", "e9"])
    #expect(actions[1].text == "${password}")
    #expect(usage.provider == "codex:gpt-6.3-astra" && usage.promptTokens == 11104 && usage.outputTokens == 17)

    let args = recorder.arguments.joined(separator: " ")
    for flag in ["exec", "--ephemeral", "--ignore-user-config", "-s read-only", "-m gpt-6.3-astra", #"model_reasoning_effort="low""#,
                 "--disable shell_tool", "--json"] { #expect(args.contains(flag), "\(flag)") }
    let prompt = try #require(recorder.request?.prompt)
    #expect(prompt.hasPrefix("Answer directly. Do not use tools or run commands. Screen elements:\n@e1 "))
    #expect(prompt.contains("be careful") && prompt.contains("password=${password}"))
    // Structured output needs every property required and nothing extra allowed.
    let schema = try JSONSerialization.jsonObject(with: Data(recorder.request!.schema.utf8)) as! [String: Any]
    #expect(schema["additionalProperties"] as? Bool == false)
    #expect(recorder.request?.image == nil)
  }

  @Test(arguments: [#"{"intent":"none","actions":[]}"#, #"{"intent":"act","actions":[]}"#,
                    #"{"intent":"act","actions":[{"type":"tap","ref":"@e99","text":""}]}"#])
  func refusesWhatIsNotOnScreen(_ answer: String) async throws {
    let (intent, _) = try await provider(fixture(answer)).treeDecider.decide(context("x"))
    if case .unsupported = intent {} else { Issue.record("\(intent)") }
  }

  @Test func groundsInNormalisedCoordinates() async throws {
    let recorder = Recorder()
    let (point, usage) = try await provider(fixture(#"{"x":500,"y":250}"#), recorder)
      .visionGrounder.ground(instruction: "I tap Login", screenshot: shot, screenSize: screen)
    #expect(point == Point(x: 201, y: 218.5))
    #expect(usage.lane == .vision)
    #expect(recorder.request?.image == Data([9]))
    let (nothing, _) = try await provider(fixture(#"{"x":-1,"y":-1}"#)).visionGrounder.ground(instruction: "x", screenshot: shot, screenSize: screen)
    #expect(nothing == nil)
  }

  @Test func judges() async throws {
    let recorder = Recorder()
    let (v, usage) = try await provider(fixture(#"{"verdict":true,"reason":"an alert says Success"}"#), recorder)
      .judge.judge(Assertion(kind: .freeform, statement: "a success alert is open"), tree: successAlert, screenshot: shot)
    #expect(v.passed && v.reason == "an alert says Success" && usage.lane == .judge)
    #expect(recorder.request?.prompt.contains("using only the phone screenshot") == true)
  }

  @Test func usageLimitIsNamed() async {
    let out = CodexProcessOutput(stdout: #"{"type":"turn.failed","error":{"message":"You've hit your usage limit. Try again later."}}"#,
                                 stderr: "", exitCode: 1)
    do {
      _ = try await provider(out).judge.judge(Assertion(kind: .freeform, statement: "x"), tree: loginScreen, screenshot: nil)
      Issue.record("expected an error")
    } catch let e as UnderstudyError { #expect(e.code == "codex-limit") } catch { Issue.record("\(error)") }
  }

  @Test func failuresThrow() {
    #expect(throws: UnderstudyError.self) { try CodexCLIProvider.parse(CodexProcessOutput(stdout: "", stderr: "not signed in", exitCode: 1)) }
    #expect(throws: UnderstudyError.self) { try CodexCLIProvider.object(CodexReply(message: "not json")) }
  }

  /// The real process plumbing, with a shell script standing in for codex.
  @Test func runsAnExecutableWithSchemaImageAndStdin() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fake-codex-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let script = dir.appendingPathComponent("codex")
    try Data(#"""
      #!/bin/sh
      prompt=$(cat)
      case "$*" in *--output-schema*-i*screen.png\ -) ;; *) echo "bad arguments: $*" >&2; exit 2 ;; esac
      case "$prompt" in *"phone screenshot"*) ;; *) echo "no prompt" >&2; exit 3 ;; esac
      echo '{"type":"item.completed","item":{"type":"agent_message","text":"{\"x\":0,\"y\":1000}"}}'
      echo '{"type":"turn.completed","usage":{"input_tokens":1,"output_tokens":2}}'
      """#.utf8).write(to: script)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    let p = CodexCLIProvider(executable: script.path, timeoutSeconds: 20)
    let (point, _) = try await p.visionGrounder.ground(instruction: "x", screenshot: shot, screenSize: screen)
    #expect(point == Point(x: 0, y: 874))

    try Data("#!/bin/sh\nsleep 30\n".utf8).write(to: script)
    let slow = CodexCLIProvider(executable: script.path, timeoutSeconds: 0.3)
    do {
      _ = try await slow.visionGrounder.ground(instruction: "x", screenshot: shot, screenSize: screen)
      Issue.record("expected a timeout")
    } catch let e as UnderstudyError { #expect(e.code == "codex-timeout") }
  }
}
