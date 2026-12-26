// Test data substitution and secrets.
//
// A step is rendered in two forms:
//   engine  – plain values substituted, secrets left as `${name}` tokens. This is what deciders (heuristic or model)
//             see, so no model ever receives a secret. The token is swapped for the value only at injection time.
//   display – the same with secrets shown as ••••. This is what goes to events, results, reports and memory keys.
import Foundation
import UnderstudyCore

/// Resolves `secret:<name>` references. Order: explicit overrides (handed over by the CLI), environment, Keychain.
public struct SecretResolver: Sendable {
  public static let scheme = "secret:"
  public static var envPrefix: String { EngineEnv.name("SECRET_") }
  public static var keychainService: String { Brand.productName }

  var overrides: [String: String]     // full environment variable name -> value
  var useKeychain: Bool
  public init(overrides: [String: String] = [:], useKeychain: Bool = true) {
    self.overrides = overrides; self.useKeychain = useKeychain
  }

  /// "secret:keychain/wdio-password" and "secret:wdio-password" both name `wdio-password`.
  public static func name(ofReference ref: String) -> String {
    var n = String(ref.dropFirst(scheme.count)).trimmingCharacters(in: .whitespaces)
    for p in ["keychain/", "env/"] where n.hasPrefix(p) { n = String(n.dropFirst(p.count)) }
    return n
  }
  public static func envName(for name: String) -> String {
    envPrefix + String(name.uppercased().map { ($0.isLetter || $0.isNumber) && $0.isASCII ? $0 : "_" })
  }

  /// `secret://env/NAME` and `secret://keychain/<service>/<account>`, the form the tool catalogue uses too.
  public static let urlScheme = "secret://"
  /// Environment variables that `secret://env/NAME` references in `text` name.
  public static func environmentNames(in text: String) -> [String] {
    let re = try! NSRegularExpression(pattern: #"secret://env/([A-Za-z_][A-Za-z0-9_]*)"#)
    let ns = text as NSString
    return Array(Set(re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) })).sorted()
  }

  public func resolve(reference: String) throws -> String {
    if reference.hasPrefix(Self.urlScheme) { return try resolveURL(reference) }
    let name = Self.name(ofReference: reference)
    let env = Self.envName(for: name)
    if let v = overrides[env] ?? ProcessInfo.processInfo.environment[env], !v.isEmpty { return v }
    if useKeychain {
      // `security` is used instead of SecItem so that items created with `security add-generic-password` (which
      // trust that tool) can be read without a Keychain prompt blocking an unattended run.
      let r = Shell.run("/usr/bin/security", ["find-generic-password", "-s", Self.keychainService, "-a", name, "-w"], timeout: 30)
      if r.status == 0 {
        let v = r.stdout.hasSuffix("\n") ? String(r.stdout.dropLast()) : r.stdout
        if !v.isEmpty { return v }
      }
    }
    throw UnderstudyError("secret", "secret \"\(name)\" not found: set \(env), or add it with `security add-generic-password -s \(Self.keychainService) -a \(name) -w`")
  }

  private func resolveURL(_ reference: String) throws -> String {
    let path = String(reference.dropFirst(Self.urlScheme.count))
    let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    switch parts.first {
    case "env" where parts.count == 2 && !parts[1].isEmpty:
      if let v = overrides[parts[1]] ?? ProcessInfo.processInfo.environment[parts[1]], !v.isEmpty { return v }
      throw UnderstudyError("secret", "\(reference) is not set: export \(parts[1])")
    case "keychain" where parts.count == 3 && useKeychain:
      let r = Shell.run("/usr/bin/security", ["find-generic-password", "-s", parts[1], "-a", parts[2], "-w"], timeout: 30)
      let v = r.stdout.hasSuffix("\n") ? String(r.stdout.dropLast()) : r.stdout
      if r.status == 0, !v.isEmpty { return v }
      throw UnderstudyError("secret", "\(reference): no Keychain item with service \(parts[1]) and account \(parts[2])")
    default:
      throw UnderstudyError("secret", "\(reference): step data supports secret://env/NAME and secret://keychain/<service>/<account>")
    }
  }
}

public struct TemplateData: Sendable {
  public static let mask = "••••"
  var plain: [String: String] = [:]
  var secrets: [String: String] = [:]
  private var references: [String: String] = [:] // literal reference -> placeholder name, even when unused
  private var secretNames: Set<String> = []

  public init(plain: [String: String] = [:], secrets: [String: String] = [:]) {
    secretNames = Set(secrets.keys)
    self.plain = plain; self.secrets = secrets.filter { !$0.value.isEmpty }
  }

  /// Merges front-matter data with run overrides. Only secrets that `usedIn` refers to are looked up.
  public init(meta: [String: String], overrides: [String: String], usedIn texts: [String], resolver: SecretResolver) throws {
    let used = texts.reduce(into: Set<String>()) { acc, t in Self.placeholders(in: t).forEach { acc.insert($0) } }
    for (k, v) in meta where v.hasPrefix(SecretResolver.scheme) { references[v] = k }
    for (k, v) in meta.merging(overrides, uniquingKeysWith: { _, o in o }) {
      if v.hasPrefix(SecretResolver.scheme) {
        secretNames.insert(k); references[v] = k
        if used.contains(k) { secrets[k] = try resolver.resolve(reference: v) }
      } else if !v.isEmpty, meta[k]?.hasPrefix(SecretResolver.scheme) == true || Self.namesASecret(k) {
        secretNames.insert(k)
        secrets[k] = v            // declared a secret (a literal override stays one), or named like one
      } else {
        plain[k] = v
      }
    }
  }

  /// `password`, `apiToken`, `card_pin`: treated as secret even when the playbook spells out the value.
  static func namesASecret(_ key: String) -> Bool {
    let words = key.replacingOccurrences(of: "([A-Z]+)([A-Z][a-z])", with: "$1 $2", options: .regularExpression)
      .replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression).lowercased()
    let compact = words.filter(\.isLetter)
    return compact.range(of: #"passw|passphrase|passcode|secret|token|credential|apikey"#, options: .regularExpression) != nil
      || words.range(of: #"(^|[^a-z])(pwd|pin|otp|cvv|cvc)([^a-z]|$)"#, options: .regularExpression) != nil
  }

  private static let pattern = try! NSRegularExpression(pattern: #"<([^<>{}\n]+)>|\$\{([^<>{}\n]+)\}"#)

  static func placeholders(in text: String) -> [String] {
    let ns = text as NSString
    return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { name(of: $0, in: ns) }
  }
  private static func name(of m: NSTextCheckingResult, in ns: NSString) -> String {
    let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
    return ns.substring(with: r).trimmingCharacters(in: .whitespaces)
  }
  /// One pass, so a substituted value is never itself expanded.
  private func replace(_ text: String, _ value: (String) -> String?) -> String {
    let ns = text as NSString
    var out = "", last = 0
    for m in Self.pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
      guard let v = value(Self.name(of: m, in: ns)) else { continue }
      out += ns.substring(with: NSRange(location: last, length: m.range.location - last)) + v
      last = m.range.location + m.range.length
    }
    return out + ns.substring(from: last)
  }
  public static func token(_ name: String) -> String { "${\(name)}" }
  public func engineText(_ t: String) -> String {
    tokenise(replace(t) { plain[$0] ?? (secretNames.contains($0) ? Self.token($0) : nil) })
  }
  public func displayText(_ t: String) -> String { mask(engineText(t)) }
  /// Only for injection and for checking assertions in memory.
  func reveal(_ t: String) -> String { replace(t) { secrets[$0] } }

  /// Replace longest literals first without reprocessing the tokens we emit.
  private func redact(_ text: String, as replacement: (String) -> String) -> String {
    guard !secretNames.isEmpty else { return text }
    var literals = references
    for (name, value) in secrets.sorted(by: { $0.key < $1.key }) { literals[value] = name }
    for name in secretNames { literals[Self.token(name)] = name; literals["<\(name)>"] = name }
    let keys = literals.keys.sorted { $0.count > $1.count }
    var rest = text[...], out = ""
    while !rest.isEmpty {
      guard let match = keys.compactMap({ key in rest.range(of: key).map { ($0, key) } })
        .min(by: { $0.0.lowerBound < $1.0.lowerBound }) else { break }
      out += rest[..<match.0.lowerBound] + replacement(literals[match.1]!)
      rest = rest[match.0.upperBound...]
    }
    return out + rest
  }
  public func mask(_ t: String) -> String { redact(t) { _ in Self.mask } }
  func tokenise(_ t: String) -> String { redact(t, as: Self.token) }

  func modelMeta(_ meta: PlaybookMeta) -> PlaybookMeta {
    var data = plain.mapValues(tokenise)
    for name in secretNames { data[name] = Self.token(name) }
    return PlaybookMeta(id: tokenise(meta.id), data: data, notes: meta.notes.map(engineText))
  }
  func secretTokens(in t: String) -> [String] { Self.placeholders(in: t).filter { secrets[$0] != nil }.map(Self.token) }
  func containsSecretValue(_ t: String?) -> Bool { t.map { mask($0) != $0 } ?? false }

  func map(_ tree: UITree, _ f: (String) -> String) -> UITree {
    guard !secretNames.isEmpty else { return tree }
    var t = tree
    t.elements = tree.elements.map { e in
      var e = e
      e.label = e.label.map(f); e.value = e.value.map(f); e.identifier = e.identifier.map(f)
      return e
    }
    return t
  }
  func map(_ a: PlannedAction, _ f: (String) -> String) -> PlannedAction {
    var a = a
    a.identifier = a.identifier.map(f); a.label = a.label.map(f); a.text = a.text.map(f)
    return a
  }
  func map(_ a: Assertion, _ f: (String) -> String) -> Assertion {
    Assertion(kind: a.kind, target: a.target.map(f), expected: a.expected.map(f), statement: f(a.statement))
  }
  func engineStep(_ s: PlaybookStep) -> PlaybookStep {
    var s = s
    s.text = engineText(s.text); s.docString = s.docString.map(engineText)
    s.dataTable = s.dataTable?.map { $0.map(engineText) }
    return s
  }
}
