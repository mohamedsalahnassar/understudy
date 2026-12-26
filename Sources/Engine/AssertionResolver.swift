// Does a proposal change an assertion? The proposal's step text carries no keyword (and may start with And/But), so the
// step's effective keyword is read from the playbook. If the step can't be found there, it counts as an assertion change
// (fail closed), because a wrong "not an assertion" would let one reviewer approve what needs two.
import Foundation
import GovernanceKit
import PlaybookKit
import UnderstudyCore

public enum AssertionResolver {
  public static func affects(_ p: Proposal, project: URL) -> Bool {
    if AssertionChange.affects(p) { return true }
    return !resolvesToNonAssertion(p, project: project)
  }

  /// true only when the step was found in the playbook and its effective keyword is Given/When.
  static func resolvesToNonAssertion(_ p: Proposal, project: URL) -> Bool {
    let path = p.playbookPath.hasPrefix("/") ? p.playbookPath : project.appendingPathComponent(p.playbookPath).path
    guard let book = try? PlaybookParser.parse(fileAt: URL(fileURLWithPath: path)) else { return false }
    let scenarios = book.scenarios.filter { $0.name == p.scenario }
    guard !scenarios.isEmpty else { return false }
    func bare(_ s: String) -> String {
      var t = s.trimmingCharacters(in: .whitespaces)
      for kw in ["given ", "when ", "then ", "and ", "but ", "* "] where t.lowercased().hasPrefix(kw) { t = String(t.dropFirst(kw.count)); break }
      return t.trimmingCharacters(in: .whitespaces)
    }
    let want = bare(p.stepText)
    for sc in scenarios {
      if sc.steps.indices.contains(p.stepIndex), bare(sc.steps[p.stepIndex].text) == want {
        let k = sc.steps[p.stepIndex].effectiveKeyword
        return k == .given || k == .when
      }
    }
    // The index didn't line up (a playbook edited since): accept only if every step with that text is a Given/When.
    let same = scenarios.flatMap(\.steps).filter { bare($0.text) == want }
    guard !same.isEmpty else { return false }
    return same.allSatisfy { $0.effectiveKeyword == .given || $0.effectiveKeyword == .when }
  }
}
