// OpenAPI 3.x adapter: one tool per allowed operationId.
import Foundation
import GovernanceKit
import UnderstudyCore
import Yams

struct OpenAPIAdapter: ToolAdapter {
  struct Param { var name: String; var location: String; var required: Bool; var schema: [String: Any] }
  struct Operation {
    var id: String; var method: String; var path: String; var params: [Param]
    var bodyProps: [String]?        // flattened object properties, or nil for a single `body` argument
    var hasBody: Bool; var bodyRequired: Bool
    var spec: ToolSpec
  }

  var config: OpenAPIConfig
  var specURL: URL
  var baseURL: String?              // from the environment profile / source
  var session: URLSession
  var source: String { config.name }
  private let ops: [String: Operation]
  private let loadError: String?

  init(config: OpenAPIConfig, specURL: URL, baseURL: String?) {
    self.config = config; self.specURL = specURL
    let cfg = URLSessionConfiguration.ephemeral
    cfg.timeoutIntervalForRequest = config.timeout; cfg.timeoutIntervalForResource = config.timeout * 2
    cfg.httpCookieStorage = nil
    self.session = URLSession(configuration: cfg)
    var found: [String: Operation] = [:]; var err: String?; var base = baseURL
    do {
      let text = try String(contentsOf: specURL, encoding: .utf8)
      let doc = normalizeYAML(try Yams.load(yaml: text)) as? [String: Any] ?? [:]
      guard doc["openapi"] != nil else { throw UnderstudyError("tools", "\(specURL.path): not an OpenAPI 3.x document (no `openapi:` key)") }
      if base == nil, let servers = doc["servers"] as? [[String: Any]], let u = servers.first?["url"] as? String, u.contains("://") { base = u }
      found = Self.operations(doc: doc, source: config.name, allow: config.allow)
    } catch { err = "\(error)" }
    self.ops = found; self.loadError = err; self.baseURL = base
  }

  private static func deref(_ node: Any?, _ root: [String: Any], depth: Int = 0) -> [String: Any] {
    guard var d = node as? [String: Any] else { return [:] }
    var n = 0
    while let ref = d["$ref"] as? String, ref.hasPrefix("#/"), n < 8 {
      var cur: Any = root
      for part in ref.dropFirst(2).split(separator: "/") {
        let key = part.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
        cur = (cur as? [String: Any])?[key] ?? [:]
      }
      d = (cur as? [String: Any]) ?? [:]; n += 1
    }
    return d
  }

  static func operations(doc: [String: Any], source: String, allow: [String]?) -> [String: Operation] {
    var out: [String: Operation] = [:]
    let paths = doc["paths"] as? [String: Any] ?? [:]
    for (path, item) in paths.sorted(by: { $0.key < $1.key }) {
      let pathItem = deref(item, doc)
      let shared = (pathItem["parameters"] as? [Any]) ?? []
      for method in ["get", "put", "post", "delete", "patch", "head", "options"] {
        guard let raw = pathItem[method] as? [String: Any], let id = raw["operationId"] as? String else { continue }
        if let allow, !allow.contains(id) { continue }
        var params: [Param] = []
        for p in shared + ((raw["parameters"] as? [Any]) ?? []) {
          let d = deref(p, doc)
          guard let name = d["name"] as? String, let loc = d["in"] as? String else { continue }
          params.removeAll { $0.name == name && $0.location == loc }
          params.append(Param(name: name, location: loc, required: loc == "path" || (d["required"] as? Bool ?? false), schema: deref(d["schema"], doc)))
        }
        var props: [String: Any] = [:]; var required: [String] = []
        for p in params where ["path", "query", "header"].contains(p.location) {
          var s = p.schema; if s.isEmpty { s = ["type": "string"] }
          props[p.name] = s; if p.required { required.append(p.name) }
        }
        var bodyProps: [String]?; var hasBody = false; var bodyRequired = false
        if let rb = raw["requestBody"] {
          let body = deref(rb, doc)
          let content = body["content"] as? [String: Any] ?? [:]
          let media = content["application/json"] ?? content.first(where: { $0.key.contains("json") })?.value
          if media != nil || !content.isEmpty {
            hasBody = true; bodyRequired = body["required"] as? Bool ?? false
            let schema = deref((media as? [String: Any])?["schema"], doc)
            if let bp = schema["properties"] as? [String: Any] {
              bodyProps = Array(bp.keys)
              for (k, v) in bp where props[k] == nil { props[k] = deref(v, doc) }
              for r in (schema["required"] as? [String]) ?? [] { required.append(r) }
            } else {
              props["body"] = schema.isEmpty ? ["type": "object"] : schema
              if bodyRequired { required.append("body") }
            }
          }
        }
        var input: [String: Any] = ["type": "object", "properties": props]
        if !required.isEmpty { input["required"] = Array(Set(required)).sorted() }
        let m = method.uppercased()
        let summary = [raw["summary"] as? String, raw["description"] as? String].compactMap { $0 }.joined(separator: ". ")
        let readOnly = (raw["x-read-only"] as? Bool) ?? (m == "GET" || m == "HEAD")
        let destructive = (raw["x-destructive"] as? Bool) ?? (m == "DELETE")
        let spec = ToolSpec(name: "\(source).\(id)", source: source, kind: .openapi,
                            description: (summary.isEmpty ? id : summary) + " [\(m) \(path)]",
                            inputSchemaJSON: JSON.string(input), outputSchemaJSON: nil, readOnly: readOnly, destructive: destructive)
        out[id] = Operation(id: id, method: m, path: path, params: params, bodyProps: bodyProps, hasBody: hasBody, bodyRequired: bodyRequired, spec: spec)
      }
    }
    return out
  }

  func specs() async throws -> [ToolSpec] {
    if let loadError { throw UnderstudyError("tools", "openapi \(config.name): \(loadError)") }
    return ops.values.map(\.spec).sorted { $0.name < $1.name }
  }

  private static func text(_ v: Any) -> String {
    if let n = v as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
    if let s = v as? String { return s }
    if v is [String: Any] || v is [Any] { return JSON.string(v) }
    return String(describing: v)
  }

  func call(tool: String, arguments: [String: Any], context: AdapterContext) async -> AdapterOutput {
    guard let op = ops[tool] else { return .fail("unknown operation \(tool)") }
    guard let base = baseURL, !base.isEmpty else {
      return .fail("environment: no base URL for \(config.name): set `base_url` in the environment profile or the spec's servers")
    }
    var path = op.path
    var query: [URLQueryItem] = []; var headers: [String: String] = [:]
    var used = Set<String>()
    var pathAllowed = CharacterSet.urlPathAllowed; pathAllowed.remove(charactersIn: "/")
    for p in op.params {
      guard let v = arguments[p.name] else {
        if p.required { return .fail("invalid arguments: missing \(p.location) parameter \"\(p.name)\"") }
        continue
      }
      used.insert(p.name)
      switch p.location {
      case "path": path = path.replacingOccurrences(of: "{\(p.name)}", with: Self.text(v).addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? Self.text(v))
      case "query":
        if let arr = v as? [Any] { arr.forEach { query.append(URLQueryItem(name: p.name, value: Self.text($0))) } }
        else { query.append(URLQueryItem(name: p.name, value: Self.text(v))) }
      case "header": headers[p.name] = Self.text(v)
      default: break
      }
    }
    var body: Data?
    if op.hasBody {
      if op.bodyProps != nil {
        let rest = arguments.filter { !used.contains($0.key) }
        // An operation that takes a body gets one, even with no arguments: `{}` (e.g. "clear all faults").
        body = try? JSONSerialization.data(withJSONObject: rest)
      } else if let b = arguments["body"] { body = try? JSONSerialization.data(withJSONObject: b, options: [.fragmentsAllowed]) }
      else if op.method != "get" { body = Data("{}".utf8) }
    } else {
      let extra = arguments.keys.filter { !used.contains($0) }.sorted()
      if !extra.isEmpty { return .fail("invalid arguments: \(op.id) has no parameter named \(extra.map { "\"\($0)\"" }.joined(separator: ", "))") }
    }
    guard var comps = URLComponents(string: base.hasSuffix("/") ? String(base.dropLast()) + path : base + path) else {
      return .fail("environment: invalid base URL for \(config.name)")
    }
    if !query.isEmpty { comps.queryItems = query }
    guard let url = comps.url else { return .fail("invalid request URL for \(op.id)") }
    if let why = Egress.refusal(.http, url.absoluteString, component: "ToolKit.OpenAPIAdapter") { return .fail("denied: \(why)") }
    var req = URLRequest(url: url); req.httpMethod = op.method
    req.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body { req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
    for (k, v) in config.headers { req.setValue((try? await Self.resolveInline(v, context)) ?? v, forHTTPHeaderField: k) }
    for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
    if let b = config.bearer {
      do { req.setValue("Bearer " + (try await context.secret(b)), forHTTPHeaderField: "Authorization") }
      catch { return .fail("secret: \(error)") }
    }
    if let tp = context.traceparent { req.setValue(tp, forHTTPHeaderField: "traceparent") }
    do {
      let (data, resp) = try await session.data(for: req, delegate: EgressRedirectGuard.current(.http, component: "ToolKit.OpenAPIAdapter"))
      let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
      let textBody = String(decoding: data, as: UTF8.self)
      let parsed: Any = data.isEmpty ? ["status": code] : (JSON.parse(textBody) ?? ["body": textBody])
      switch code {
      case 200..<300: return AdapterOutput(ok: true, result: parsed, error: nil)
      case 500...: return .fail("environment: \(config.name) answered HTTP \(code)", result: parsed)
      default: return .fail("HTTP \(code)", result: parsed)           // a real answer: 404 = "no such order"
      }
    } catch {
      let host = url.host ?? base
      return .fail("environment: cannot reach \(host): \((error as? URLError)?.localizedDescription ?? error.localizedDescription)")
    }
  }

  private static func resolveInline(_ s: String, _ ctx: AdapterContext) async throws -> String {
    guard s.hasPrefix("secret://") else { return s }
    return try await ctx.secret(s)
  }
}
