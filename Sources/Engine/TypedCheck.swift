// Typed checks (`[id]` steps) and captures (`, captured as name`).
import Foundation
import PlaybookKit
import ToolKit
import UnderstudyCore

enum TypedCheck {
  enum Verdict { case met, unmet(String), blocked(BlockedReason.Kind, String) }

  /// Calls the tool until the expectation holds or the retry window ends. A 4xx or a wrong value at the end is a failed
  /// check (the app or backend is wrong); an `environment:` error at the end blocks the run; a policy denial blocks at once.
  static func tool(_ a: TypedAssertion, tool: String, caller: ToolCaller, timing: EngineTiming) async -> (verdict: Verdict, calls: [ToolCallRecord]) {
    await ToolTrace.$traceparent.withValue(Trace.stepParent()) { await toolInStep(a, tool: tool, caller: caller) }
  }

  private static func toolInStep(_ a: TypedAssertion, tool: String, caller: ToolCaller) async -> (verdict: Verdict, calls: [ToolCallRecord]) {
    let every = max(0.05, a.retryEverySeconds ?? 1), window = max(0, a.retryForSeconds ?? 0)
    let deadline = Clock.monoMs() + window * 1000
    var calls: [ToolCallRecord] = []
    var last: Verdict = .unmet("no answer")
    while true {
      let r = await caller.call(tool, a.args, .check)
      calls.append(r)
      if r.ok {
        let wrong = ToolJSON.mismatches(caller.scope.fill(a.expect), in: r.resultJSON)
        if wrong.isEmpty { return (.met, calls) }
        last = .unmet(wrong.joined(separator: "; "))
      } else if r.isPolicyDenial {
        return (.blocked(.policy, "\(tool): \(r.policy ?? "denied")"), calls)
      } else if r.isEnvironmentError {
        last = .blocked(.environment, "\(tool): \(r.error ?? "environment problem")")
      } else if (r.error ?? "").hasPrefix("nothing to fill") {
        return (.unmet("\(tool): \(r.error!)"), calls)
      } else {
        // A real answer: 404 means "no such order".
        last = .unmet("\(tool) answered \(r.error ?? "an error")" + (r.resultJSON.map { ": \($0.prefix(300))" } ?? ""))
      }
      guard Clock.monoMs() + every * 1000 <= deadline, !Task.isCancelled else { break }
      try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
    }
    if calls.count > 1, case let .unmet(why) = last { last = .unmet("\(why) (still so after \(calls.count) calls in \(Int(window)) s)") }
    if calls.count > 1, case let .blocked(k, why) = last { last = .blocked(k, "\(why) (for the whole \(Int(window)) s retry window)") }
    return (last, calls)
  }

  /// The L3 judge on the current screen. Nil verdict: no judge could answer (the third value says why).
  static func judge(_ claim: String, state: RunState, lanes: Lanes) async -> (UnderstudyCore.Verdict?, [ModelUsage], String?) {
    guard let j = lanes.judge else { return (nil, [], nil) }
    guard !state.request.expectZeroModelCalls else { return (nil, [], "a judge check needs a model, and this run expects none") }
    do {
      let tree = try await state.ofTheApp(try await state.snapshot())
      let shot = state.permitsModelImage(tree) ? try? await state.device.screenshot() : nil
      let a = Assertion(kind: .freeform, statement: state.data.engineText(claim))
      let (v, u) = try await j.judge(a, tree: state.data.map(tree, state.data.tokenise), screenshot: shot)
      return (v, [u], nil)
    } catch { return (nil, [], "the judge failed: \(error)") }
  }

  /// Reads a value off the screen: text shaped like the backticked example, else the text next to the named label.
  static func capture(_ cap: (body: String, name: String, example: String?), state: RunState, timing: EngineTiming) async throws -> String {
    let deadline = Clock.monoMs() + timing.assertWindowMs
    while true {
      let tree = try await state.ofTheApp(try await state.snapshot())
      if let v = find(cap, in: tree) { return v }
      guard Clock.monoMs() < deadline else { break }
      try await state.pause()
    }
    let what = cap.example.map { "no text like `\($0)`" } ?? "nothing next to \(label(in: cap.body).map { "\"\($0)\"" } ?? "the named label")"
    throw StepFailure(deviation: .assertionFailed, message: "\(what) on screen to capture as \(cap.name)")
  }

  static func find(_ cap: (body: String, name: String, example: String?), in tree: UITree) -> String? {
    let texts = tree.elements.flatMap { [$0.label, $0.value].compactMap { $0 } }.filter { !$0.isEmpty }
    if let ex = cap.example, let re = try? NSRegularExpression(pattern: "(?<![A-Za-z0-9])" + StepAnnotations.pattern(like: ex) + "(?![A-Za-z0-9])") {
      for t in texts {
        let ns = t as NSString
        if let m = re.firstMatch(in: t, range: NSRange(location: 0, length: ns.length)) { return ns.substring(with: m.range) }
      }
      return nil
    }
    guard let name = label(in: cap.body) else { return nil }
    let els = tree.elements
    guard let i = els.firstIndex(where: { ($0.label ?? "").localizedCaseInsensitiveContains(name) }) else { return nil }
    if let v = els[i].value, !v.isEmpty { return v }
    let l = els[i].label ?? ""
    if let r = l.range(of: name, options: .caseInsensitive) {
      let rest = l[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: ": ").union(.whitespaces))
      if !rest.isEmpty { return rest }
    }
    return els[(i + 1)...].first { $0.role == "text" && !($0.label ?? "").isEmpty }?.label
  }

  /// `**Order number**` or `"Order number"` in the step.
  static func label(in body: String) -> String? {
    for p in [#"\*\*([^*]+)\*\*"#, #""([^"]+)""#] {
      if let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: body, range: NSRange(location: 0, length: (body as NSString).length)) {
        return (body as NSString).substring(with: m.range(at: 1))
      }
    }
    return nil
  }
}
