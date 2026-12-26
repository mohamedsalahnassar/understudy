// Secret references: secret://keychain/<service>/<account>, secret://env/<NAME>, secret://op/<vault>/<item>/<field>.
// Values are read only when a call needs them and are never stored by this type.
import Foundation
import GovernanceKit
import UnderstudyCore

public struct SuiteSecretResolver: SecretResolver {
  var environment: [String: String]
  public init(environment: [String: String]? = nil) { self.environment = environment ?? ProcessInfo.processInfo.environment }

  public static let referencePattern = "secret://[A-Za-z0-9_.:@~+=%-]+(?:/[A-Za-z0-9_.:@~+=%-]+)*"

  public func resolve(_ reference: String) async throws -> String {
    guard reference.hasPrefix("secret://") else {
      throw UnderstudyError("secret", "\"\(reference)\" is not a secret:// reference (expected secret://keychain/<service>/<account>, secret://env/<NAME> or secret://op/<vault>/<item>/<field>)")
    }
    let rest = String(reference.dropFirst("secret://".count))
    let parts = rest.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
    let scheme = parts[0], path = parts.count > 1 ? parts[1] : ""
    switch scheme {
    case "env":
      guard !path.isEmpty else { throw UnderstudyError("secret", "\(reference): missing variable name") }
      guard let v = environment[path], !v.isEmpty else { throw UnderstudyError("secret", "\(reference): environment variable \(path) is not set") }
      return v
    case "keychain":
      let sp = path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
      guard sp.count == 2, !sp[0].isEmpty, !sp[1].isEmpty else {
        throw UnderstudyError("secret", "\(reference): expected secret://keychain/<service>/<account>")
      }
      // `security` rather than SecItem: items made with `security add-generic-password` read without a prompt.
      let r = await ProcessRunner.run("/usr/bin/security", ["find-generic-password", "-s", sp[0], "-a", sp[1], "-w"], timeout: 20)
      guard r.status == 0, r.launchError == nil else {
        throw UnderstudyError("secret", "\(reference): no Keychain item with service \"\(sp[0])\" and account \"\(sp[1])\"")
      }
      let v = r.stdout.hasSuffix("\n") ? String(r.stdout.dropLast()) : r.stdout
      guard !v.isEmpty else { throw UnderstudyError("secret", "\(reference): the Keychain item is empty") }
      return v
    case "op":
      guard path.split(separator: "/").count >= 3 else { throw UnderstudyError("secret", "\(reference): expected secret://op/<vault>/<item>/<field>") }
      guard let op = Self.findExecutable("op", environment: environment) else {
        throw UnderstudyError("secret", "\(reference): the 1Password CLI (`op`) is not installed; install it or use secret://env/… or secret://keychain/…")
      }
      // Org policy lock: the 1Password CLI reaches 1Password's servers; it needs `process:op` in egressAllow.
      if let why = Egress.refusal(.process, op, component: "ToolKit.SecretResolver") { throw UnderstudyError("secret", "\(reference): \(why)") }
      let r = await ProcessRunner.run(op, ["read", "op://\(path)"], timeout: 30)
      guard r.status == 0, r.launchError == nil else { throw UnderstudyError("secret", "\(reference): `op read` failed (is 1Password unlocked?)") }
      let v = r.stdout.hasSuffix("\n") ? String(r.stdout.dropLast()) : r.stdout
      guard !v.isEmpty else { throw UnderstudyError("secret", "\(reference): the 1Password field is empty") }
      return v
    default:
      throw UnderstudyError("secret", "\(reference): unknown secret scheme \"\(scheme)\" (use keychain, env or op)")
    }
  }

  static func findExecutable(_ name: String, environment: [String: String]) -> String? {
    let path = (environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
    for dir in path.split(separator: ":") {
      let p = "\(dir)/\(name)"
      if FileManager.default.isExecutableFile(atPath: p) { return p }
    }
    return nil
  }
}
