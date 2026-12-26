// `.suite/prerequisites.yaml`, which tells the planner how to check and satisfy predicates without a model.
// Format: docs/guide/prerequisites.md.
import Foundation
import UnderstudyCore
import Yams

/// One entry of a recipe: a tool call (with optional `expect`, `capture`, `repeat`) or a deep link (`open_url`).
public struct RecipeStep: Hashable, Sendable {
  public var tool: String?
  public var args: [String: String] = [:]
  public var expect: [String: String] = [:]    // path -> JSON literal text (may hold placeholders)
  public var capture: [String: String] = [:]   // name -> path; the value goes to `captured.<name>`
  public var repeatCount: String?              // "{{value}}" or a number
  public var openURL: String?
  public init(tool: String? = nil, args: [String: String] = [:], expect: [String: String] = [:], capture: [String: String] = [:],
              repeatCount: String? = nil, openURL: String? = nil) {
    self.tool = tool; self.args = args; self.expect = expect; self.capture = capture; self.repeatCount = repeatCount; self.openURL = openURL
  }
}

public struct PrerequisiteRecipe: Hashable, Sendable {
  public var predicate: String                 // the predicate name it serves, e.g. "user.logged_in"
  public var probe: RecipeStep?                // read-only check: true when the call works and `expect` holds
  public var satisfy: [RecipeStep]
  public init(predicate: String, probe: RecipeStep? = nil, satisfy: [RecipeStep] = []) {
    self.predicate = predicate; self.probe = probe; self.satisfy = satisfy
  }
}

public enum PrerequisiteRecipes {
  public static let fileName = "prerequisites.yaml"

  /// The first `.suite/prerequisites.yaml` walking up from `folder`, like `.suite/tools.yaml`.
  public static func find(from folder: URL) -> URL? {
    var dir = folder.standardizedFileURL
    while true {
      let f = dir.appendingPathComponent(".suite").appendingPathComponent(fileName)
      if FileManager.default.fileExists(atPath: f.path) { return f }
      let up = dir.deletingLastPathComponent()
      if up.path == dir.path { return nil }
      dir = up
    }
  }

  public static func load(_ url: URL) throws -> [String: PrerequisiteRecipe] {
    let text: String
    do { text = try String(contentsOf: url, encoding: .utf8) } catch {
      throw UnderstudyError("prerequisites", "\(url.path): cannot read: \(error.localizedDescription)")
    }
    return try parse(text, file: url.path)
  }

  public static func parse(_ text: String, file: String = "prerequisites.yaml") throws -> [String: PrerequisiteRecipe] {
    func fail(_ n: Node?, _ m: String) -> UnderstudyError {
      UnderstudyError("prerequisites", "\(file):\(((n?.mark?.line) ?? 0) + 1): \(m)")
    }
    let root: Node?
    do { root = try Yams.compose(yaml: text) } catch { throw UnderstudyError("prerequisites", "\(file): invalid YAML: \(error)") }
    guard let root else { return [:] }
    guard let map = root.mapping else { throw fail(root, "expected a map of predicate name: { probe, satisfy }") }
    var out: [String: PrerequisiteRecipe] = [:]
    for (k, v) in map {
      guard let name = k.scalar?.string, !name.isEmpty else { throw fail(k, "predicate names must be plain strings") }
      guard let body = v.mapping else { throw fail(v, "`\(name)` must be a map with `probe` and/or `satisfy`") }
      var r = PrerequisiteRecipe(predicate: name)
      for (bk, bv) in body {
        switch bk.scalar?.string {
        case "probe": r.probe = try step(bv, "\(name).probe", fail)
        case "satisfy":
          guard let seq = bv.sequence else { throw fail(bv, "`\(name).satisfy` must be a list") }
          r.satisfy = try seq.map { try step($0, "\(name).satisfy", fail) }
        default: throw fail(bk, "unknown key `\(bk.scalar?.string ?? "?")` under `\(name)` (use probe, satisfy)")
        }
      }
      if let p = r.probe, p.tool == nil { throw fail(v, "`\(name).probe` must call a tool") }
      if r.probe == nil, r.satisfy.isEmpty { throw fail(v, "`\(name)` has neither `probe` nor `satisfy`") }
      out[name] = r
    }
    return out
  }

  private static func step(_ n: Node, _ key: String, _ fail: (Node?, String) -> UnderstudyError) throws -> RecipeStep {
    guard let m = n.mapping else { throw fail(n, "each `\(key)` entry must be a map with `tool` or `open_url`") }
    var s = RecipeStep()
    func strings(_ v: Node, _ what: String) throws -> [String: String] {
      guard let mm = v.mapping else { throw fail(v, "`\(key).\(what)` must be a map") }
      var out: [String: String] = [:]
      for (a, b) in mm {
        guard let name = a.scalar?.string else { throw fail(a, "`\(key).\(what)` keys must be plain strings") }
        out[name] = what == "expect" ? FrontMatter.jsonLiteral(b) : (b.scalar?.string ?? FrontMatter.jsonLiteral(b))
      }
      return out
    }
    for (k, v) in m {
      switch k.scalar?.string {
      case "tool": s.tool = v.scalar?.string
      case "args": s.args = try strings(v, "args")
      case "expect": s.expect = try strings(v, "expect")
      case "capture": s.capture = try strings(v, "capture")
      case "repeat": s.repeatCount = v.scalar?.string
      case "open_url": s.openURL = v.scalar?.string
      default: throw fail(k, "unknown key `\(k.scalar?.string ?? "?")` in `\(key)` (use tool, args, expect, capture, repeat, open_url)")
      }
    }
    guard (s.tool == nil) != (s.openURL == nil) else { throw fail(n, "a `\(key)` entry needs exactly one of `tool` and `open_url`") }
    for p in s.expect.keys.sorted() + s.capture.values.sorted() where JSONPathLite.parse(p) == nil {
      throw fail(n, "`\(p)` in `\(key)` is not a supported path (use `$.a.b` or `$.items[0].sku`)")
    }
    return s
  }
}
