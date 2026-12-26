// Schema-level checks on a parsed playbook.
import Foundation
import UnderstudyCore

public enum PlaybookValidator {
  /// On a scenario or a playbook: it only performs steps (setup, a smoke walk-through) and is allowed to check nothing.
  public static let actionOnlyTag = "action-only"
  public static func isActionOnly(_ s: PlaybookScenario, in p: Playbook) -> Bool {
    (s.tags + p.meta.tags).contains { $0 == actionOnlyTag || $0 == "@" + actionOnlyTag }
  }

  /// Returns one message per problem; an empty array means the playbook is valid.
  public static func validate(_ p: Playbook) -> [String] {
    let file = (p.path as NSString).lastPathComponent
    var errors: [String] = []
    func add(_ message: String, line: Int? = nil) {
      errors.append(line.map { "\(file):\($0): \(message)" } ?? "\(file): \(message)")
    }

    if p.meta.id.isEmpty || p.meta.extra["idSource"] == "filename" {
      add("front-matter `id` is missing")
    } else if p.meta.id.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) == nil {
      add("front-matter `id` \"\(p.meta.id)\" may only contain letters, digits, `.`, `_` and `-`")
    }
    if p.featureName.isEmpty { add("the Feature has no name") }

    if p.meta.app.isEmpty { add("front-matter `app` is missing (platform -> bundle id or package)") }
    for platform in p.meta.platforms where (p.meta.app[platform.rawValue] ?? "").isEmpty {
      add("no app id for declared platform `\(platform.rawValue)` (add app.\(platform.rawValue))")
    }

    do { _ = try InterruptionPolicy(p.meta.extra[InterruptionPolicy.key]) } catch { add((error as? UnderstudyError)?.message ?? "\(error)") }

    if p.scenarios.isEmpty { add("no scenarios (a Scenario Outline needs an Examples table with at least one row)") }

    var names = Set<String>()
    var reported = Set<String>()
    for s in p.scenarios {
      if !names.insert(s.name).inserted { add("duplicate scenario name \"\(s.name)\"", line: s.line) }
      if s.steps.isEmpty {
        add("scenario \"\(s.name)\" has no steps", line: s.line)
        continue
      }
      let then = s.steps.filter { $0.effectiveKeyword == .then }
      if !isActionOnly(s, in: p), then.allSatisfy({ StepWording.instructs($0.text) && !StepWording.instructsAndStatesOutcome($0.text) }) {
        add("scenario \"\(s.name)\" has no Then step\(then.isEmpty ? "" : " that states an outcome"), so it asserts nothing"
          + " (tag it `@\(actionOnlyTag)` if that is intended)", line: s.line)
      }
      for step in s.steps {
        if step.text.isEmpty { add("empty step", line: step.line) }
        let texts = [step.text, step.docString ?? ""] + (step.dataTable?.flatMap { $0 } ?? [])
        for name in texts.flatMap(placeholders) where p.meta.data[name] == nil {
          if reported.insert("\(step.line):\(name)").inserted {
            add("unknown placeholder `\(name)` (not an Examples column and not in front-matter `data`)", line: step.line)
          }
        }
      }
    }
    for (key, list) in [("requires", p.meta.requires), ("provides", p.meta.provides), ("invalidates", p.meta.invalidates ?? [])] {
      for raw in list {
        do { _ = try PredicateParser.parse(raw) } catch { add("\(key): \((error as? UnderstudyError)?.message ?? "\(error)")") }
      }
    }
    let declared = p.meta.assertions ?? [:]
    var named = Set<String>()
    for s in p.scenarios {
      for step in s.steps {
        guard let ref = StepAnnotations.check(in: step.text) else { continue }
        guard declared[ref.id] != nil else {
          if named.insert("\(step.line):\(ref.id)").inserted {
            add("step refers to the check `[\(ref.id)]`, but front-matter `assertions` has no `\(ref.id)`"
              + (declared.isEmpty ? "" : " (declared: \(declared.keys.sorted().joined(separator: ", ")))"), line: step.line)
          }
          continue
        }
      }
    }
    for (id, a) in declared.sorted(by: { $0.key < $1.key }) {
      for path in a.expect.keys where JSONPathLite.parse(path) == nil {
        add("assertions.\(id).expect: `\(path)` is not a supported path (use `$.a.b` or `$.lines[0].sku`)")
      }
    }
    for (name, value) in p.meta.data.sorted(by: { $0.key < $1.key }) where value == "secret:" {
      add("data.\(name): `secret:` needs a secret name")
    }
    return errors
  }

  /// Problems that don't stop a run: tools the catalogue doesn't list (it may not be loadable offline).
  /// `knownTools` nil means no catalogue was available, so nothing can be said about tool names.
  public static func warnings(_ p: Playbook, knownTools: Set<String>?) -> [String] {
    guard let known = knownTools else { return [] }
    let file = (p.path as NSString).lastPathComponent
    var used: [(String, String)] = []
    for c in p.meta.setup ?? [] { used.append(("setup", c.tool)) }
    for c in p.meta.teardown ?? [] { used.append(("teardown", c.tool)) }
    for (id, a) in (p.meta.assertions ?? [:]).sorted(by: { $0.key < $1.key }) { if let t = a.tool { used.append(("assertions.\(id)", t)) } }
    var seen = Set<String>()
    return used.filter { !known.contains($0.1) && seen.insert($0.1).inserted }
      .map { "\(file): \($0.0) uses the tool `\($0.1)`, which the tool catalogue does not list" }
  }

  /// Names used as `${name}` or `<name>`.
  static func placeholders(_ text: String) -> [String] {
    let re = try! NSRegularExpression(pattern: "\\$\\{([A-Za-z_][A-Za-z0-9_. -]*)\\}|<([A-Za-z_][A-Za-z0-9_-]*)>")
    let ns = text as NSString
    return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
      ns.substring(with: m.range(at: m.range(at: 1).location == NSNotFound ? 2 : 1))
    }
  }
}
