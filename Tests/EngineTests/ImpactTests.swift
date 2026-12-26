import Foundation
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct ImpactTests {
  private func book(_ id: String, _ steps: [String], covers: String? = nil) -> (String, Playbook, String) {
    var p = Bench.playbook(when: steps, then: ["I should see \"Done\""]); p.meta.id = id
    if let covers { p.meta.extra["covers"] = covers }
    return ("playbooks/\(id).feature.md", p, "proven")
  }
  private let diff = """
    diff --git a/App/Login.swift b/App/Login.swift
    --- a/App/Login.swift
    +++ b/App/Login.swift
    @@ -3 +3 @@ struct Login
    -    Button("Log in") { go() }
    +    Button("Sign in") { go() }
    @@ -9,0 +10,2 @@
    +    Text("Forgot your password?")
    +    // key: "login.key"
    diff --git a/App/Pay.kt b/App/Pay.kt
    --- a/App/Pay.kt
    +++ b/App/Pay.kt
    @@ -1 +1 @@
    --- not a header
    +val x = 1
    diff --git a/README.md b/README.md
    --- a/README.md
    +++ b/README.md
    @@ -1 +1 @@
    -"Log in"
    +"x"
    """

  @Test func findsWhatNamesAChangedText() {
    let changes = ImpactFinder.parse(diff)
    #expect(changes.map(\.path) == ["App/Login.swift", "App/Pay.kt", "README.md"])
    #expect(changes[1].removed == ["-- not a header"], "a removed line can look like a header")
    let i = ImpactFinder.find(changes: changes, playbooks: [book("other", ["I tap \"Home\""]), book("login", ["I tap \"Log in\""]), book("pay", ["I tap \"Buy\""], covers: #"["App/Pay*"]"#)], base: "main")
    #expect(i.affected.map(\.id) == ["login", "pay"])
    #expect(i.affected[0].atRisk == ["I tap \"Log in\""])
    #expect(i.uncovered.isEmpty)
    #expect(i.newTexts == ["Forgot your password?", "Sign in"])
  }

  @Test func saysWhatNobodyAnswersFor() {
    let i = ImpactFinder.find(changes: ImpactFinder.parse(diff), playbooks: [], base: "main")
    #expect(i.uncovered == ["App/Login.swift", "App/Pay.kt"])
  }

  @Test func globs() {
    #expect(ImpactFinder.matches("App/**/*.swift", "App/a/b/C.swift") && ImpactFinder.matches("App/**/*.swift", "App/C.swift"))
    #expect(!ImpactFinder.matches("App/*.swift", "App/a/C.swift") && ImpactFinder.matches("App", "App/a/C.swift") && !ImpactFinder.matches("App", "Apple/C.swift"))
  }

  @Test func aCheckThatWentAwayIsSaid() {
    let before = Bench.playbook(then: ["I should see \"Success\"", "I should not see \"Error\""]), after = Bench.playbook(then: ["I should see \"Success\""])
    #expect(ImpactFinder.checkChanges("a", before: before, after: after) == [.init(playbook: "a", scenario: "Login", kind: "removed", check: "I should not see \"Error\"")])
    #expect(ImpactFinder.checkChanges("a", before: before, after: nil).count == 2)
  }

  @Test func readsARealRepository() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("impact-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    func write(_ p: String, _ t: String) throws {
      let u = root.appendingPathComponent(p)
      try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(t.utf8).write(to: u)
    }
    func git(_ a: String...) throws {
      let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
      p.arguments = ["-C", root.path, "-c", "user.name=t", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + a
      p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
      try p.run(); p.waitUntilExit(); #expect(p.terminationStatus == 0, "\(a)")
    }
    let test = "---\nid: login\napp:\n  ios: a.b\n---\n# Feature: Login\n\n## Scenario: One\n\n* When I tap \"Log in\"\n* Then I should see \"Hello\"\n"
    try write("App/Login.swift", "Button(\"Log in\")\n"); try write("playbooks/login.feature.md", test)
    try git("init", "-q", "-b", "main"); try git("add", "."); try git("commit", "-q", "-m", "one"); try git("switch", "-q", "-c", "work")
    try write("App/Login.swift", "Button(\"Sign in\")\n"); try write("App/New.swift", "Text(\"Brand new\")\n")
    try write("playbooks/login.feature.md", test.replacingOccurrences(of: "Hello", with: "Hi"))
    let i = try ImpactFinder.run(root: root, base: nil)
    #expect(i.base == "main" && i.affected.map(\.path) == ["playbooks/login.feature.md"])
    #expect(i.uncovered == ["App/New.swift"] && i.newTexts.contains("Brand new"))
    #expect(i.checkChanges.map(\.kind) == ["removed", "added"])
    #expect(throws: (any Error).self) { try ImpactFinder.run(root: root, base: "--output=x") }
  }
}
