// `.suite/discovery.yaml`: the questionnaire answers (`DiscoveryAnswers`), how they compile into guard rules and other
// project files, and the 17 questions themselves. No secrets: accounts hold `secret://` references only.
import Foundation
import UnderstudyCore
import Yams

public enum DiscoveryFile {
  public static let relativePath = ".suite/discovery.yaml"

  /// First `<relative>` walking up from `start` (a file or a folder).
  public static func findFile(_ relative: String, from start: URL) -> URL? {
    var isDir: ObjCBool = false
    var dir = start
    if FileManager.default.fileExists(atPath: start.path, isDirectory: &isDir), !isDir.boolValue { dir = start.deletingLastPathComponent() }
    dir = dir.standardizedFileURL
    while true {
      let candidate = dir.appendingPathComponent(relative)
      if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
      let parent = (dir.path as NSString).deletingLastPathComponent
      if parent == dir.path || parent.isEmpty { return nil }
      dir = URL(fileURLWithPath: parent, isDirectory: true)
    }
  }
  public static func find(from start: URL) throws -> URL? { findFile(relativePath, from: start) }

  public static func load(_ url: URL) throws -> DiscoveryAnswers? {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
    return try parse(text, file: url.path)
  }

  public static func parse(_ text: String, file: String = "discovery.yaml") throws -> DiscoveryAnswers {
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return DiscoveryAnswers() }
    let a: DiscoveryAnswers
    do { a = try YAMLDecoder().decode(DiscoveryAnswers.self, from: text) } catch {
      throw UnderstudyError("discovery", "\(file): cannot read the answers: \(error)")
    }
    try validate(a, file: file)
    return a
  }

  /// Refuses anything that looks like a credential: an account's `secret` must be a `secret://` reference.
  public static func validate(_ a: DiscoveryAnswers, file: String = "discovery.yaml") throws {
    for acc in a.accounts ?? [] {
      if let s = acc.secret, !s.isEmpty, !s.hasPrefix("secret://") {
        throw UnderstudyError("discovery", "\(file): account \"\(acc.role)\" has a secret that is not a secret:// reference. Store the credential in the Keychain, an environment variable or 1Password and refer to it as secret://keychain/<service>/<account>, secret://env/<NAME> or secret://op/<vault>/<item>/<field>")
      }
    }
    if let why = PermissionKind.problem(a.allowedPermissions ?? []) { throw UnderstudyError("discovery", "\(file): \(why)") }
    if let p = a.modelPolicy, !["offline", "local", "frontier", "auto"].contains(p) {
      throw UnderstudyError("discovery", "\(file): modelPolicy must be offline, local, frontier or auto, not \"\(p)\"")
    }
  }

  public static func save(_ a: DiscoveryAnswers, to url: URL) throws {
    try validate(a)
    let body = try YAMLEncoder().encode(a)
    let text = "# Discovery answers (the 17 questions). Credentials are never stored here: accounts use secret:// references.\n" + body
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url, options: .atomic)
  }

  // MARK: Rules

  /// Question 12: each line becomes a deny rule. A line starting with `confirm:` asks instead of denying.
  public static func rules(from a: DiscoveryAnswers) -> [ForbiddenRule] {
    (a.forbidden ?? []).compactMap { raw in
      var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      var effect = ForbiddenRule.Effect.deny
      if s.lowercased().hasPrefix("confirm:") { effect = .confirm; s = String(s.dropFirst("confirm:".count)).trimmingCharacters(in: .whitespaces) }
      guard !s.isEmpty else { return nil }
      return ForbiddenRule(pattern: s, effect: effect, reason: "listed under \"never do\" (question 12)", source: "questionnaire 12")
    }
  }

  /// `policy.deny_actions` of a tools.yaml.
  public static func denyActions(in tools: URL) throws -> [ForbiddenRule] {
    guard let text = try? String(contentsOf: tools, encoding: .utf8),
          let top = try? Yams.load(yaml: text) as? [String: Any], let policy = top["policy"] as? [String: Any],
          let list = policy["deny_actions"] as? [Any] else { return [] }
    return list.compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map {
      ForbiddenRule(pattern: $0, reason: "listed under deny_actions in tools.yaml", source: "policy (\(tools.lastPathComponent))")
    }
  }

  // MARK: Compile

  public struct Compiled: Codable, Sendable {
    public var rules: [ForbiddenRule]
    public var deepLinkShortcuts: [String]
    public var interruptHints: [String]
    public var outOfScope: [String]
    public var modelPolicy: String?
    public var toolsStubWritten: Bool
  }

  /// Compiles the answers next to the project: `.understudy/discovery/compiled.json` (rules, deep-link shortcuts for the
  /// App Map, pop-up hints for the interrupt handlers, the model policy) and, when the answers name data tools and the
  /// project has no tools.yaml, a commented `.suite/tools.yaml` stub. Never overwrites an existing tools.yaml.
  @discardableResult
  public static func compile(_ a: DiscoveryAnswers, project: URL) throws -> Compiled {
    let fm = FileManager.default
    var stubWritten = false
    let tools = project.appendingPathComponent(".suite/tools.yaml")
    if let t = a.dataTools, !t.isEmpty, !fm.fileExists(atPath: tools.path) {
      let lines = t.map { "#   - \($0)" }.joined(separator: "\n")
      let stub = """
      # Tool catalogue stub written by `understudy discover init` from question 6. Turn each line into a source, then delete the comments.
      # You named:
      \(lines)
      #
      # environments:
      #   staging: { base_url: "https://staging.example.com" }
      # sources:
      #   - openapi: path/to/openapi.yaml
      #     name: my-api
      #     allow: [create_test_user]
      #     auth: { bearer: "secret://env/MY_API_TOKEN" }
      policy:
        read_only_by_default: true
        mutating_requires: ["env in (staging)"]
        deny_actions: []   # UI labels the action guard must never tap (see docs/guide/discovery.md)

      """
      try fm.createDirectory(at: tools.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(stub.utf8).write(to: tools, options: .atomic)
      stubWritten = true
    }
    let c = Compiled(rules: BuiltinGuardRules.rules + rules(from: a),
                     deepLinkShortcuts: (a.deepLinks ?? []).map { "open \($0)" },
                     interruptHints: (a.expectedPopups ?? []).map { "expect: \($0)" },
                     outOfScope: a.outOfScope ?? [], modelPolicy: a.modelPolicy, toolsStubWritten: stubWritten)
    let out = project.appendingPathComponent(".understudy/discovery/compiled.json")
    try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
    try EngineJSON.encoder(pretty: true).encode(c).write(to: out, options: .atomic)
    return c
  }

  // MARK: The questions

  public struct Question: Sendable {
    public enum Kind: Sendable { case text, list, yesNo, choice([String]), accounts }
    public var number: Int
    public var key: String
    public var prompt: String
    public var kind: Kind
    public var hint: String
  }

  /// The plan's seventeen questions. Question 3 fills three fields (builds, environments, production), so it appears as
  /// three prompts that share the number.
  public static let questions: [Question] = [
    .init(number: 1, key: "appSummary", prompt: "What does the app do, in two sentences, and who are its users (retail, business, internal)?", kind: .text, hint: "planner context, feature naming"),
    .init(number: 2, key: "criticalJourneys", prompt: "List the 5-10 journeys that would cost you money or customers if they broke.", kind: .list, hint: "most important first"),
    .init(number: 3, key: "builds", prompt: "Which builds should I test (simulator .app/.apk path, scheme or build command)?", kind: .list, hint: "builds"),
    .init(number: 3, key: "environments", prompt: "Which environments exist (dev, staging, UAT)?", kind: .list, hint: "environments"),
    .init(number: 3, key: "productionAllowed", prompt: "Is production ever allowed?", kind: .yesNo, hint: "no unless you say yes"),
    .init(number: 4, key: "accounts", prompt: "Which test accounts and roles exist? Give each as role=secret://... (never a password).", kind: .accounts, hint: "secret://keychain/<service>/<account>, secret://env/<NAME>, secret://op/<vault>/<item>/<field>"),
    .init(number: 5, key: "otp", prompt: "How do sign-in, OTP and 2FA work in test environments (fixed code, test phone, email inbox, bypass flag)?", kind: .text, hint: "OTP tool or bypass"),
    .init(number: 6, key: "dataTools", prompt: "Can test data be created or reset by API, script, seed or admin panel? Point me at the OpenAPI spec, MCP server or script.", kind: .list, hint: "tool catalogue"),
    .init(number: 7, key: "backendChecks", prompt: "Which backend systems confirm that a journey really succeeded (orders, payments, ledger, CRM, analytics)?", kind: .list, hint: "backend assertions"),
    .init(number: 8, key: "featureFlags", prompt: "Which feature flags or A/B experiments are live, and can I force them?", kind: .list, hint: "flag overrides"),
    .init(number: 9, key: "locales", prompt: "Which locales, regions, currencies and accessibility settings matter (Dynamic Type, dark mode, RTL)?", kind: .list, hint: "run matrix"),
    .init(number: 10, key: "deepLinks", prompt: "Which deep links or URL schemes exist?", kind: .list, hint: "App Map shortcuts"),
    .init(number: 11, key: "expectedPopups", prompt: "What first-run flows, permission prompts, rating prompts or pop-ups should I expect?", kind: .list, hint: "interrupt handlers"),
    .init(number: 11, key: "allowedPermissions", prompt: "Which permission prompts may discovery allow (\(PermissionKind.allCases.map(\.rawValue).joined(separator: ", ")))? All others are declined.", kind: .list, hint: "allowed permissions"),
    .init(number: 12, key: "forbidden", prompt: "What must I never do (real payments, messaging real people, deleting accounts, changing passwords, calling support)? Use the words on the button; prefix with confirm: to be asked instead of blocked.", kind: .list, hint: "action deny-list"),
    .init(number: 13, key: "outOfScope", prompt: "Which areas are out of scope or under construction?", kind: .list, hint: "exploration exclusions"),
    .init(number: 14, key: "uiStack", prompt: "Does the app use SwiftUI/UIKit, Jetpack Compose/Views, React Native, Flutter or web views? Do controls have accessibility identifiers?", kind: .text, hint: "perception strategy"),
    .init(number: 15, key: "devices", prompt: "Which devices, OS versions and screen sizes matter?", kind: .list, hint: "device matrix"),
    .init(number: 16, key: "modelPolicy", prompt: "Which models may see screenshots and test data?", kind: .choice(["offline", "local", "frontier", "auto"]), hint: "offline: no model; local: this Mac only; frontier/auto: cloud allowed"),
    .init(number: 17, key: "approval", prompt: "Who approves playbook changes, and should approval be mandatory?", kind: .text, hint: "approval policy"),
  ]

  /// Sets one answer from text (comma- or newline-separated for lists). Empty text leaves the answer unset.
  public static func set(_ q: Question, from text: String, in a: inout DiscoveryAnswers) throws {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return }
    let list = t.split(whereSeparator: { $0 == "\n" || $0 == ";" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    switch q.key {
    case "appSummary": a.appSummary = t
    case "criticalJourneys": a.criticalJourneys = list.map { Journey(name: $0) }
    case "builds": a.builds = list
    case "environments": a.environments = list
    case "productionAllowed": a.productionAllowed = ["y", "yes", "true"].contains(t.lowercased())
    case "accounts":
      a.accounts = try list.map { item in
        let parts = item.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        let secret = parts.count > 1 ? parts[1] : nil
        if let secret, !secret.hasPrefix("secret://") {
          throw UnderstudyError("discovery", "account \"\(parts[0])\": only secret:// references are accepted, never a password")
        }
        return DiscoveryAnswers.Account(role: parts[0], secret: secret)
      }
    case "otp": a.otp = t
    case "dataTools": a.dataTools = list
    case "backendChecks": a.backendChecks = list
    case "featureFlags": a.featureFlags = list
    case "locales": a.locales = list
    case "deepLinks": a.deepLinks = list
    case "expectedPopups": a.expectedPopups = list
    case "allowedPermissions":
      let names = list.flatMap { $0.split(separator: ",") }.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
      if let why = PermissionKind.problem(names) { throw UnderstudyError("discovery", why) }
      a.allowedPermissions = names
    case "forbidden": a.forbidden = list
    case "outOfScope": a.outOfScope = list
    case "uiStack": a.uiStack = t
    case "devices": a.devices = list
    case "modelPolicy":
      guard ["offline", "local", "frontier", "auto"].contains(t.lowercased()) else { throw UnderstudyError("discovery", "the model policy is offline, local, frontier or auto") }
      a.modelPolicy = t.lowercased()
    case "approval": a.approval = t
    default: break
    }
  }
}
