// Which playbooks a code change may touch, from the change itself: no model, no index to keep up to date.
// It is a list of candidates with reasons, not a verdict. Who changed the code decides, and a run is the proof.
import Foundation
import PlaybookKit
import UnderstudyCore

public struct Impact: Codable, Sendable {
  public struct Hit: Codable, Sendable {
    public var path: String, id: String, title: String
    public var score: Int
    public var reasons: [String]
    /// Steps that name a text the change took away: these are likely to fail.
    public var atRisk: [String]
    public var proof: String
  }
  /// A difference in what a playbook expects, for whoever reviews the change.
  public struct CheckChange: Codable, Equatable, Sendable { public var playbook: String, scenario: String, kind: String, check: String }
  /// App code changed and no playbook names or covers it, or some of it. That is no sign of safety: a changed price rule has no text to match.
  public struct Fallback: Codable, Equatable, Sendable {
    public var reason: String
    /// Those tagged `smoke`. When none is: all of them if nothing matched at all, else none.
    public var playbooks: [String]
  }
  public var base: String
  public var changedFiles: [String]
  public var affected: [Hit]
  /// App files that no playbook answers for: is something worth a new test in them?
  public var uncovered: [String]
  /// Texts the change adds to the app that no playbook names.
  public var newTexts: [String]
  public var checkChanges: [CheckChange]
  public var notes: [String]
  public var fallback: Fallback?
  /// What to run: the affected ones, and the fallback when there is one.
  public var toRun: [String] { let a = affected.map(\.path); return a + (fallback?.playbooks ?? []).filter { !a.contains($0) } }
}

public enum ImpactFinder {
  /// `covers:` in the front-matter: paths or globs of the code a playbook answers for.
  public static let key = "covers"
  static let code: Set<String> = ["swift", "m", "mm", "kt", "java", "dart", "ts", "tsx", "js", "jsx", "xml", "storyboard", "xib", "strings", "xcstrings", "json", "arb", "cs", "xaml", "vue",
                                 "svelte", "css", "scss", "c", "cc", "cpp", "h", "hpp", "kts", "gradle", "plist"]

  static func covers(_ p: Playbook) -> [String] {
    guard let raw = p.meta.extra[key]?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return [] }
    return (try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String]) ?? [raw]
  }

  /// `*` within a folder, `**` across folders. A folder's name covers all that is in it.
  static func matches(_ glob: String, _ path: String) -> Bool {
    let g = glob.hasPrefix("./") ? String(glob.dropFirst(2)) : glob
    if !g.contains("*") { return path == g || path.hasPrefix(g.hasSuffix("/") ? g : g + "/") }
    var re = "", i = g.startIndex
    while i < g.endIndex {
      if g[i...].hasPrefix("**/") { re += "(?:.*/)?"; i = g.index(i, offsetBy: 3) }
      else if g[i...].hasPrefix("**") { re += ".*"; i = g.index(i, offsetBy: 2) }
      else if g[i] == "*" { re += "[^/]*"; i = g.index(after: i) }
      else { re += NSRegularExpression.escapedPattern(for: String(g[i])); i = g.index(after: i) }
    }
    return path.range(of: "^\(re)$", options: .regularExpression) != nil
  }

  struct FileChange { var path: String, removed: [String] = [], added: [String] = [] }

  /// A unified diff with no context lines.
  static func parse(_ diff: String) -> [FileChange] {
    var out: [FileChange] = [], old = "", inHunk = false
    for l in diff.components(separatedBy: "\n") {
      if l.hasPrefix("diff --git ") { inHunk = false; old = "" }
      else if !inHunk, l.hasPrefix("--- ") { old = name(l) }
      else if !inHunk, l.hasPrefix("+++ ") { let n = name(l); out.append(FileChange(path: n.isEmpty ? old : n)) }
      else if l.hasPrefix("@@") { inHunk = true }
      else if inHunk, let i = out.indices.last {
        if l.hasPrefix("-") { out[i].removed.append(String(l.dropFirst())) } else if l.hasPrefix("+") { out[i].added.append(String(l.dropFirst())) }
      }
    }
    return out
  }
  private static func name(_ l: String) -> String {
    var p = String(l.dropFirst(4))
    if p.hasPrefix("\""), p.hasSuffix("\"") { p = String(p.dropFirst().dropLast()) }
    if p == "/dev/null" { return "" }
    return p.hasPrefix("a/") || p.hasPrefix("b/") ? String(p.dropFirst(2)) : p
  }

  /// Texts a person could see and names a step could use: what stands in quotes, between tags, or after `key:` in a strings file.
  static func texts(_ lines: [String]) -> Set<String> {
    var out = Set<String>()
    for l in lines {
      for pattern in [#""((?:[^"\\]|\\.)*)""#, #"'((?:[^'\\]|\\.)*)'"#, #"`([^`$]*)`"#, #">([^<>{}]+)<"#] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
        let ns = l as NSString
        for m in re.matches(in: l, range: NSRange(location: 0, length: ns.length)) {
          let t = ns.substring(with: m.range(at: 1)).replacingOccurrences(of: "\\\"", with: "\"").trimmingCharacters(in: .whitespacesAndNewlines)
          if t.count >= 2, t.count <= 120, t.contains(where: \.isLetter) { out.insert(t) }
        }
      }
    }
    return out
  }
  /// Reads like something on a screen rather than a key, a path or a format.
  static func isShown(_ t: String) -> Bool {
    guard let f = t.first(where: { $0.isLetter }), f.isUppercase || t.contains(" ") else { return false }
    return t.range(of: #"[/\\{}<>=;_]|^\w+\.\w|https?:|\$\(|%[@dsf]"#, options: .regularExpression) == nil
  }

  static func quoted(_ s: String) -> [String] { s.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element).filter { !$0.isEmpty } }

  static func find(changes: [FileChange], playbooks: [(path: String, playbook: Playbook, standing: String)], base: String) -> Impact {
    let isPlaybook = { (p: String) in p.hasSuffix(Brand.playbookExtension) }
    let app = changes.filter { !isPlaybook($0.path) && code.contains(($0.path as NSString).pathExtension.lowercased()) && !isTest($0.path) }
    var hits: [Impact.Hit] = [], covered = Set<String>(), named = Set<String>()
    let perFile = app.map { c -> (file: String, gone: Set<String>, new: Set<String>) in
      let before = texts(c.removed), after = texts(c.added)
      return (c.path, before.subtracting(after), after.subtracting(before))
    }
    // Moved to another file is not gone.
    let addedAnywhere = perFile.reduce(into: Set<String>()) { $0.formUnion($1.new) }
    for (path, p, standing) in playbooks {
      var score = 0, reasons: [String] = [], risk: [String] = []
      let steps = p.scenarios.flatMap(\.steps).map(\.text)
      let names = Set(steps.flatMap(quoted).map { $0.lowercased() })
      named.formUnion(names)
      let globs = covers(p)
      for c in perFile {
        if globs.contains(where: { matches($0, c.file) }) { score += 5; covered.insert(c.file); reasons.append("covers \(c.file)") }
        let gone = c.gone.subtracting(addedAnywhere).filter { names.contains($0.lowercased()) }.sorted()
        if !gone.isEmpty {
          score += 10 * gone.count; covered.insert(c.file)
          reasons.append("\(c.file) no longer has " + gone.map { "\"\($0)\"" }.joined(separator: ", "))
          risk += steps.filter { s in quoted(s).contains { q in gone.contains { $0.lowercased() == q.lowercased() } } }
        }
        let touched = c.new.filter { names.contains($0.lowercased()) }.sorted()
        if !touched.isEmpty { score += 2 * touched.count; covered.insert(c.file); reasons.append("\(c.file) now has " + touched.map { "\"\($0)\"" }.joined(separator: ", ")) }
      }
      if changes.contains(where: { $0.path == path }) { score += 1; reasons.append("the playbook itself was changed") }
      if score > 0 {
        var seen = Set<String>()
        hits.append(.init(path: path, id: p.meta.id, title: p.meta.title ?? p.featureName, score: score, reasons: reasons, atRisk: risk.filter { seen.insert($0).inserted }, proof: standing))
      }
    }
    let fresh = perFile.flatMap(\.new).filter { isShown($0) && !named.contains($0.lowercased()) }
    let open = app.map(\.path).filter { !covered.contains($0) }
    return Impact(base: base, changedFiles: changes.map(\.path), affected: hits.sorted { ($1.score, $0.path) < ($0.score, $1.path) },
                  uncovered: open, newTexts: Array(Set(fresh)).sorted(), checkChanges: [], notes: [],
                  fallback: open.isEmpty ? nil : fallback(playbooks.map { ($0.path, $0.playbook) }, open: open, partly: !covered.isEmpty))
  }

  private static func fallback(_ books: [(path: String, playbook: Playbook)], open: [String], partly: Bool) -> Impact.Fallback {
    let unknown = "The risk is unknown: app code changed, and no playbook names or covers any of it."
    let smoke = books.filter { b in (b.playbook.meta.tags + b.playbook.scenarios.flatMap(\.tags)).contains { ["smoke", "@smoke"].contains($0.lowercased()) } }
    if partly {
      // A new label next to a new price rule: the label finds its test, and nothing would say a word about the price.
      let some = "Part of the risk is unknown: no playbook names or covers \(open[0])\(open.count == 1 ? "" : " and \(open.count - 1) more")."
      return .init(reason: some + (smoke.isEmpty ? " None is tagged @smoke, so none is added; think of what else could break." : " Run those tagged @smoke as well."), playbooks: smoke.map(\.path))
    }
    if books.isEmpty { return .init(reason: unknown + " There are no playbooks to run.", playbooks: []) }
    return .init(reason: unknown + (smoke.isEmpty ? " Run them all; none is tagged @smoke." : " Run at least those tagged @smoke."), playbooks: (smoke.isEmpty ? books : smoke).map(\.path))
  }

  static func isTest(_ p: String) -> Bool { p.range(of: #"(^|/)(__tests__|androidTest|test|tests|[A-Za-z]*Tests)/|\.(test|spec)\.[a-z]+$|Tests?\.(swift|kt|java)$|(^|/)(package(-lock)?|tsconfig|composer)\.json$|(^|/)\.[^/]+/"#, options: .regularExpression) != nil }

  /// What a playbook expected before and expects now. A check that went away is the thing a reviewer must see.
  static func checkChanges(_ path: String, before: Playbook?, after: Playbook?) -> [Impact.CheckChange] {
    func checks(_ p: Playbook?) -> [(scenario: String, check: String)] {
      (p?.scenarios ?? []).flatMap { s in s.steps.filter { Prover.isCheck($0.text) }.map { (s.name, $0.text) } }
    }
    let b = checks(before), a = checks(after)
    let gone = b.filter { x in !a.contains { $0 == x } }, new = a.filter { x in !b.contains { $0 == x } }
    return gone.map { .init(playbook: path, scenario: $0.scenario, kind: "removed", check: $0.check) } + new.map { .init(playbook: path, scenario: $0.scenario, kind: "added", check: $0.check) }
  }

  // MARK: With git

  /// The changes since `base` (committed, staged, unstaged and new files) in the project at `root`.
  public static func run(root: URL, base: String?) throws -> Impact {
    func git(_ a: [String]) -> (status: Int32, out: String) {
      let p = Process(), pipe = Pipe()
      p.executableURL = URL(fileURLWithPath: "/usr/bin/git"); p.arguments = ["-C", root.path, "-c", "core.quotepath=off"] + a
      p.standardOutput = pipe; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
      guard (try? p.run()) != nil else { return (127, "") }
      let d = pipe.fileHandleForReading.readDataToEndOfFile()
      p.waitUntilExit()
      return (p.terminationStatus, String(decoding: d, as: UTF8.self))
    }
    guard git(["rev-parse", "--is-inside-work-tree"]).status == 0 else { throw UnderstudyError("affected", "\(root.path) is not in a git repository") }
    if let b = base, b.hasPrefix("-") { throw UnderstudyError("affected", "\"\(b)\" is not a branch or commit") }
    let candidates = base.map { [$0] } ?? ["origin/HEAD", "origin/main", "origin/master", "main", "master"]
    var from = "HEAD", name = "HEAD", notes: [String] = []
    if let c = candidates.first(where: { git(["rev-parse", "--verify", "--quiet", $0 + "^{commit}"]).status == 0 }) {
      let m = git(["merge-base", c, "HEAD"])
      guard m.status == 0 else { throw UnderstudyError("affected", "\(c) and the current branch have no commit in common") }
      from = m.out.trimmingCharacters(in: .whitespacesAndNewlines); name = c
    } else if let base { throw UnderstudyError("affected", "git knows no branch or commit \"\(base)\"") } else { notes.append("no main branch was found, so only uncommitted changes count") }
    var changes = parse(git(["diff", "--no-color", "--no-ext-diff", "--unified=0", "--relative", "--no-renames", from, "--", "."]).out)
    for f in git(["ls-files", "--others", "--exclude-standard", "--", "."]).out.split(separator: "\n").map(String.init) where !f.hasPrefix(Brand.workDirName + "/") {
      let u = root.appendingPathComponent(f)
      guard code.contains(u.pathExtension.lowercased()) || f.hasSuffix(Brand.playbookExtension), (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 < 1_000_000,
            let t = try? String(contentsOf: u, encoding: .utf8) else { continue }
      changes.append(FileChange(path: f, added: t.components(separatedBy: "\n")))
    }
    var books: [(String, Playbook, String)] = [], broken: [String] = []
    for u in PlaybookFiles.below(root) {
      let rel = PlaybookFiles.relative(u, to: root)
      if let p = try? PlaybookParser.parse(fileAt: u) { books.append((rel, p, Prover.standing(of: p, workDir: root.appendingPathComponent(Brand.workDirName)).rawValue)) } else { broken.append(rel) }
    }
    var out = find(changes: changes, playbooks: books, base: name)
    for c in changes where c.path.hasSuffix(Brand.playbookExtension) {
      let old = git(["show", "\(from):./\(c.path)"])
      out.checkChanges += checkChanges(c.path, before: old.status == 0 ? try? PlaybookParser.parse(text: old.out, path: c.path) : nil,
                                       after: try? PlaybookParser.parse(fileAt: root.appendingPathComponent(c.path)))
    }
    if books.isEmpty { notes.append("the project has no playbooks yet") }
    notes += broken.map { "\($0) could not be read; run validate on it" }
    out.notes = notes
    return out
  }
}

public enum PlaybookFiles {
  static let skipped: Set = ["node_modules", "Pods", "DerivedData", "build"]
  public static func below(_ folder: URL) -> [URL] {
    var found: [URL] = []
    let e = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
    while let u = e?.nextObject() as? URL {
      if skipped.contains(u.lastPathComponent) { e?.skipDescendants() } else if u.lastPathComponent.hasSuffix(Brand.playbookExtension) { found.append(u) }
    }
    return found.sorted { $0.path < $1.path }
  }
  static func relative(_ u: URL, to root: URL) -> String {
    let r = root.resolvingSymlinksInPath().path, p = u.resolvingSymlinksInPath().path
    return p.hasPrefix(r + "/") ? String(p.dropFirst(r.count + 1)) : p
  }
}
