// SuiteToolCatalog: the run-time catalogue. Loads .suite/tools.yaml, builds the adapters, enforces policy,
// resolves secrets inside `call`, redacts everything that leaves it, and writes the audit line.
import Foundation
import UnderstudyCore

public struct ToolCatalogOptions: Sendable {
  public var toolsFile: URL?              // `--tools <path>`; otherwise found by walking up from `searchFrom`
  public var searchFrom: URL?             // the playbook's folder (or the working directory)
  public var environment: String?         // `--env`
  public var playbookEnvironment: String? // the playbook's `env:`
  public var approvals: [String] = []     // `--approve shop-api.cancel_order`
  public var auditURL: URL?               // e.g. <run dir>/tools.jsonl
  public var traceparent: String?         // W3C trace context of the run, forwarded to MCP `_meta` and HTTP headers
  public var secrets: SecretResolver?     // default: SuiteSecretResolver()
  public init(toolsFile: URL? = nil, searchFrom: URL? = nil, environment: String? = nil, playbookEnvironment: String? = nil,
              approvals: [String] = [], auditURL: URL? = nil, traceparent: String? = nil, secrets: SecretResolver? = nil) {
    self.toolsFile = toolsFile; self.searchFrom = searchFrom; self.environment = environment
    self.playbookEnvironment = playbookEnvironment; self.approvals = approvals; self.auditURL = auditURL
    self.traceparent = traceparent; self.secrets = secrets
  }
}

final class AuditLog: @unchecked Sendable {
  private let lock = NSLock()
  var url: URL?
  init(_ url: URL?) { self.url = url }
  func write(_ line: [String: Any]) {
    lock.lock(); defer { lock.unlock() }
    guard let url else { return }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard let data = (JSON.string(line) + "\n").data(using: .utf8) else { return }
    if let h = try? FileHandle(forWritingTo: url) { defer { try? h.close() }; _ = try? h.seekToEnd(); try? h.write(contentsOf: data) }
    else { try? data.write(to: url) }
  }
}

public final class SuiteToolCatalog: ToolCatalog, @unchecked Sendable {
  public let configFile: URL
  public let activeEnvironment: String?
  public let redactor = SecretRedactor()
  public private(set) var policy: PolicyEngine
  public var auditURL: URL? { get { audit.url } set { audit.url = newValue } }

  private let config: ToolsConfig
  private let env: [String: String]
  private let secrets: SecretResolver
  private let traceparent: String?
  private let audit: AuditLog
  private var adapters: [String: ToolAdapter] = [:]
  private var adapterOrder: [String] = []
  private var buildErrors: [String: String] = [:]
  private let lock = NSLock()
  private var loaded: Task<Loaded, Never>?

  struct Loaded { var specs: [ToolSpec]; var bySource: [String: String]; var errors: [String: String] }

  public static func discover(_ o: ToolCatalogOptions) throws -> SuiteToolCatalog {
    var file = o.toolsFile
    if file == nil {
      let from = o.searchFrom ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
      file = ToolsConfig.find(from: from)
    }
    guard let file else {
      throw UnderstudyError("tools", "no .suite/tools.yaml found from \((o.searchFrom?.path) ?? FileManager.default.currentDirectoryPath) upwards; create one or pass --tools <path>")
    }
    return try SuiteToolCatalog(file: file, options: o)
  }

  init(file: URL, options o: ToolCatalogOptions) throws {
    let cfg = try ToolsConfig.load(file)
    config = cfg; configFile = file
    let requested = o.environment ?? o.playbookEnvironment
    var active: String?; var values: [String: String] = [:]
    if let requested {
      guard let e = cfg.environments.first(where: { $0.name == requested }) else {
        let known = cfg.environments.map(\.name)
        throw UnderstudyError("tools", "\(file.path): environment \"\(requested)\" is not defined" + (known.isEmpty ? " (the file has no `environments:`)" : " (defined: \(known.joined(separator: ", ")))"))
      }
      active = e.name; values = e.values
    } else if let first = cfg.environments.first { active = first.name; values = first.values }
    activeEnvironment = active; env = values
    policy = PolicyEngine(config: cfg.policy, environment: active, approvals: o.approvals)
    secrets = o.secrets ?? SuiteSecretResolver()
    traceparent = o.traceparent
    audit = AuditLog(o.auditURL)
    for s in cfg.sources { try build(s) }
  }

  private func sub(_ s: String, _ ctx: String) throws -> String { try ToolsConfig.substitute(s, env: env, envName: activeEnvironment, context: ctx) }

  private func build(_ s: SourceConfig) throws {
    let ctx = "\(configFile.path): source \"\(s.name)\""
    switch s {
    case .script(var c):
      c.run = try sub(c.run, ctx); put(ScriptAdapter(config: c, root: config.root))
    case .openapi(var c):
      c.headers = try c.headers.mapValues { try sub($0, ctx) }
      let base = try c.baseURL.map { try sub($0, ctx) } ?? env["base_url"]
      put(OpenAPIAdapter(config: c, specURL: config.path(c.spec), baseURL: base))
    case .mcp(var c):
      c.command = try c.command.map { try sub($0, ctx) }; c.args = try c.args.map { try sub($0, ctx) }
      c.env = try c.env.mapValues { try sub($0, ctx) }; c.url = try c.url.map { try sub($0, ctx) }
      put(MCPAdapter(config: c, root: config.root, secret: { [weak self] ref in
        guard let self else { throw UnderstudyError("secret", "catalog closed") }
        return try await self.resolveRef(ref)
      }))
    case .skill(let c):
      put(SkillAdapter(config: c, root: config.root))
    }
  }
  private func put(_ a: ToolAdapter) { adapters[a.source] = a; adapterOrder.append(a.source) }

  public func shutdown() async { for a in adapters.values { await a.shutdown() } }

  /// Sources that could not be loaded (spec unreadable, MCP server not starting), by source name.
  public func sourceErrors() async -> [String: String] { await load().errors }

  private func startLoad() -> Task<Loaded, Never> {
    lock.lock(); defer { lock.unlock() }
    if let t = loaded { return t }
    let order = adapterOrder, ads = adapters
    let t = Task<Loaded, Never> {
      var specs: [ToolSpec] = []; var errors: [String: String] = [:]
      for name in order {
        do { specs += try await ads[name]!.specs() } catch { errors[name] = self.redactor.redact(String(describing: error)) }
      }
      return Loaded(specs: specs, bySource: [:], errors: errors)
    }
    loaded = t
    return t
  }
  private func load() async -> Loaded { await startLoad().value }

  // MARK: ToolCatalog

  public func tools() async throws -> [ToolSpec] {
    let l = await load()
    return l.specs.filter { policy.isDenied($0.name) == nil }
  }

  public func search(_ query: String, prefer: [String], limit: Int) async throws -> [ToolSpec] {
    ToolSearch.rank(query, tools: try await tools(), prefer: prefer, limit: limit)
  }

  /// Policy decision for a tool without calling it.
  public func decision(for tool: String) async -> PolicyDecision? {
    let l = await load()
    guard let spec = resolve(tool, in: l.specs) else { return nil }
    return policy.decide(spec)
  }

  private func resolve(_ name: String, in specs: [ToolSpec]) -> ToolSpec? {
    if let s = specs.first(where: { $0.name == name }) { return s }
    // a script source can be named without ".run"
    if let a = adapters[name] as? ScriptAdapter { return specs.first { $0.name == "\(a.config.name).\(a.toolName)" } }
    return nil
  }

  static func isEgressRefusal(_ text: String) -> Bool { text.contains("egress blocked by the org policy") }

  public func call(_ tool: String, argumentsJSON: String, purpose: ToolCallPurpose) async -> ToolCallRecord {
    let started = Date(); let t0 = Clock.nowMs()
    let id = UUID().uuidString.prefix(8).lowercased()
    var policyText: String?
    var record: ToolCallRecord

    func finish(_ ok: Bool, result: Any? = nil, error: String? = nil, name: String) -> ToolCallRecord {
      ToolCallRecord(id: String(id), tool: name, purpose: purpose, argumentsJSON: redactor.redact(argumentsJSON),
                     resultJSON: result.map { redactor.redact(JSON.string($0)) }, ok: ok, error: redactor.redactOptional(error),
                     policy: policyText, attempts: 1, startedAt: started, durationMs: Clock.nowMs() - t0,
                     traceparent: ToolTrace.traceparent ?? self.traceparent)
    }

    let l = await load()
    if let spec = resolve(tool, in: l.specs), let adapter = adapters[spec.source] {
      let decision = policy.decide(spec)
      policyText = decision.text
      if !decision.allowed {
        record = finish(false, error: decision.text, name: spec.name)
      } else if let parsed = JSON.parse(argumentsJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : argumentsJSON) as? [String: Any] {
        do {
          let resolved = try await resolveSecrets(Self.coerce(parsed, spec: spec))
          let bare = String(spec.name.dropFirst(spec.source.count + 1))
          let ctx = AdapterContext(traceparent: ToolTrace.traceparent ?? traceparent, secret: { [weak self] ref in
            guard let self else { throw UnderstudyError("secret", "catalog closed") }
            return try await self.resolveRef(ref)
          })
          let out = await adapter.call(tool: bare, arguments: resolved, context: ctx)
          // An org-policy refusal can't change while the run goes on: it is a policy denial, never an environment problem to retry.
          if !out.ok, let e = out.error, Self.isEgressRefusal(e) { policyText = "denied: " + e.replacingOccurrences(of: "environment: ", with: "") }
          record = finish(out.ok, result: out.result, error: policyText != nil && !out.ok && Self.isEgressRefusal(out.error ?? "") ? policyText : out.error, name: spec.name)
        } catch {
          record = finish(false, error: "secret: \(error)", name: spec.name)
        }
      } else {
        record = finish(false, error: "invalid arguments: expected a JSON object", name: spec.name)
      }
    } else if let src = tool.split(separator: ".").first.map(String.init), let why = l.errors[src] {
      if Self.isEgressRefusal(why) {      // refused by the org policy: final, so not an `environment:` error that is retried
        policyText = "denied: source \(src) is refused: \(why)"
        record = finish(false, error: policyText, name: tool)
      } else {
        record = finish(false, error: "environment: source \(src) is unavailable: \(why)", name: tool)
      }
    } else if let g = policy.isDenied(tool) {
      policyText = "denied: matches deny \(g)"
      record = finish(false, error: policyText, name: tool)
    } else {
      record = finish(false, error: "unknown tool \"\(tool)\"; `understudy tools list` shows what is available", name: tool)
    }
    audit.write(["time": ISO8601DateFormatter().string(from: started), "tool": record.tool, "purpose": purpose.rawValue,
                 "policy": record.policy ?? NSNull(), "ok": record.ok, "durationMs": (record.durationMs * 10).rounded() / 10,
                 "arguments": JSON.parse(record.argumentsJSON) ?? record.argumentsJSON,
                 "error": record.error ?? NSNull()])
    return record
  }

  // MARK: secrets

  func resolveRef(_ ref: String) async throws -> String {
    let v = try await secrets.resolve(ref)
    redactor.register(value: v, reference: ref)
    return v
  }

  private func resolveSecrets(_ value: Any) async throws -> [String: Any] {
    guard let out = try await resolveAny(value) as? [String: Any] else { return [:] }
    return out
  }
  private func resolveAny(_ v: Any) async throws -> Any {
    switch v {
    case let s as String:
      guard s.contains("secret://") else { return s }
      let re = try! NSRegularExpression(pattern: SuiteSecretResolver.referencePattern)
      var out = s
      for m in re.matches(in: s, range: NSRange(location: 0, length: (s as NSString).length)).reversed() {
        var ref = (s as NSString).substring(with: m.range)
        while ref.hasSuffix(".") || ref.hasSuffix(" ") { ref.removeLast() }
        let value = try await resolveRef(ref)
        let r = NSRange(location: m.range.location, length: (ref as NSString).length)
        out = (out as NSString).replacingCharacters(in: r, with: value)
      }
      return out
    case let d as [String: Any]:
      var o: [String: Any] = [:]; for (k, x) in d { o[k] = try await resolveAny(x) }; return o
    case let a as [Any]: return try await a.asyncMap { try await resolveAny($0) }
    default: return v
    }
  }

  /// Arguments often arrive as text (`{{data.x}}` substitution); convert to the schema's number/boolean types.
  static func coerce(_ args: [String: Any], spec: ToolSpec) -> [String: Any] {
    guard let t = spec.inputSchemaJSON, let schema = JSON.parse(t) as? [String: Any], let props = schema["properties"] as? [String: Any] else { return args }
    var out = args
    for (k, v) in args {
      guard let s = v as? String, let p = props[k] as? [String: Any], let type = p["type"] as? String else { continue }
      switch type {
      case "integer": if let i = Int(s.trimmingCharacters(in: .whitespaces)) { out[k] = i }
      case "number": if let d = Double(s.trimmingCharacters(in: .whitespaces)) { out[k] = d }
      case "boolean": if s == "true" { out[k] = true } else if s == "false" { out[k] = false }
      case "object", "array": if let j = JSON.parse(s), (j is [String: Any]) == (type == "object") { out[k] = j }
      default: break
      }
    }
    return out
  }
}

extension Array {
  func asyncMap<T>(_ f: (Element) async throws -> T) async rethrows -> [T] {
    var out: [T] = []; for e in self { out.append(try await f(e)) }; return out
  }
}
