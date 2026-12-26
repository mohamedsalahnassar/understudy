// `stubs:` in the front-matter: a small HTTP server on this Mac that answers in place of the app's backend, so a test can show
// what the app does when the server says no, is slow, or is gone. The app has to take its server's address from a launch
// setting: `launch: { env: { API_URL: "{{stubs.url}}" } }`.
import Foundation
import GovernanceKit
import Network
import UnderstudyCore

struct StubConfig {
  static let key = "stubs"
  struct Route {
    var method: String, path: String          // `*` matches anything, in a path within or across segments
    var status = 200, headers: [String: String] = [:], body = Data(), isJSON = false
    var delayMs = 0
    /// Answers only the first N calls; later ones go to the next route that matches.
    var times: Int?
    /// Closes the connection without an answer, as a network that is gone does.
    var drop = false
    /// Hands the call to the real server.
    var pass = false
    var name: String { "\(method) \(path)" }
    func matches(_ m: String, _ p: String) -> Bool {
      (method == "*" || method == m.uppercased())
        && p.range(of: "^" + path.components(separatedBy: "*").map(NSRegularExpression.escapedPattern).joined(separator: ".*") + "$", options: .regularExpression) != nil
    }
  }
  var upstream: URL?
  var routes: [Route] = []

  /// `raw` is the front-matter value as JSON text. Nil when there is none; throws on a mistake, naming it.
  init?(_ raw: String?, fill: (String) -> String = { $0 }) throws {
    guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
    func bad(_ why: String) -> UnderstudyError { UnderstudyError("stubs", "front-matter `stubs`: \(why)") }
    // Filled inside the values, so that a value with a quote in it can't break the JSON.
    func filled(_ v: Any) -> Any {
      if let s = v as? String { return fill(s) }
      if let a = v as? [Any] { return a.map(filled) }
      if let d = v as? [String: Any] { return d.mapValues(filled) }
      return v
    }
    guard let top = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))).map(filled) as? [String: Any] else { throw bad("must be a map with `routes` and, if wanted, `upstream`") }
    if let k = top.keys.first(where: { !["upstream", "routes"].contains($0) }) { throw bad("unknown key `\(k)` (use upstream, routes)") }
    if let u = top["upstream"] {
      guard let s = u as? String, let url = URL(string: s), ["http", "https"].contains(url.scheme ?? ""), url.host != nil else { throw bad("`upstream` must be an http or https address") }
      upstream = url
    }
    guard let list = top["routes"] as? [Any] ?? (top["routes"] == nil ? [] : nil) else { throw bad("`routes` must be a list") }
    for (i, item) in list.enumerated() {
      guard let r = item as? [String: Any], let on = r["on"] as? String else { throw bad("route \(i + 1) needs `on: \"GET /path\"`") }
      let parts = on.split(separator: " ", maxSplits: 1).map(String.init)
      guard parts.count == 2, parts[1].hasPrefix("/") || parts[1].hasPrefix("*") else { throw bad("route \(i + 1): `on` must be a method and a path, such as \"GET /orders/*\"") }
      if let k = r.keys.first(where: { !["on", "status", "headers", "body", "delay", "times", "drop", "pass"].contains($0) }) {
        throw bad("route \(i + 1): unknown key `\(k)` (use on, status, headers, body, delay, times, drop, pass)")
      }
      func number(_ k: String, _ range: ClosedRange<Int>) throws -> Int? {
        guard let v = r[k] else { return nil }
        guard let n = v as? Int ?? (v as? String).flatMap(Int.init), range.contains(n) else { throw bad("route \(i + 1): `\(k)` must be a number from \(range.lowerBound) to \(range.upperBound)") }
        return n
      }
      func flag(_ k: String) throws -> Bool {
        guard let v = r[k] else { return false }
        if let b = v as? Bool { return b }
        switch v as? String { case "true"?: return true; case "false"?: return false; default: throw bad("route \(i + 1): `\(k)` must be true or false") }
      }
      var out = Route(method: parts[0].uppercased(), path: parts[1])
      out.status = try number("status", 100...599) ?? 200
      if let d = r["delay"] as? String, let m = d.wholeMatch(of: #/([0-9]+(?:\.[0-9]+)?)(ms|s)/#), let n = Double(m.1), n * (m.2 == "s" ? 1000 : 1) <= 60_000 {
        out.delayMs = Int(n * (m.2 == "s" ? 1000 : 1))                       // "3s", "500ms"
      } else { out.delayMs = try number("delay", 0...60_000) ?? 0 }
      out.times = try number("times", 1...10_000)
      out.drop = try flag("drop"); out.pass = try flag("pass")
      if let h = r["headers"] {
        guard let h = h as? [String: Any] else { throw bad("route \(i + 1): `headers` must be a map") }
        out.headers = h.mapValues { "\($0)" }
        guard !out.headers.contains(where: { ($0.key + $0.value).contains(where: \.isNewline) }) else { throw bad("route \(i + 1): a header can't hold a line break") }
      }
      if let b = r["body"] {
        if let s = b as? String {
          out.body = Data(s.utf8)
          out.isJSON = (try? JSONSerialization.jsonObject(with: out.body)) != nil
        } else {
          out.body = try JSONSerialization.data(withJSONObject: b, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]); out.isJSON = true
        }
      }
      if out.pass, upstream == nil { throw bad("route \(i + 1): `pass` needs an `upstream`") }
      routes.append(out)
    }
  }
}

/// One line of what the app asked. Paths and statuses only: bodies and headers can hold a password or a token.
struct StubCall: Codable, Equatable { var method: String, path: String, status: Int, by: String }

final class StubServer: @unchecked Sendable {
  private let config: StubConfig, listener: NWListener, log: (StubCall) -> Void
  private let queue = DispatchQueue(label: "stub-server"), lock = NSLock()
  private var used: [Int: Int] = [:], _calls: [StubCall] = [], open: [ObjectIdentifier: NWConnection] = [:]
  private static let largest = 32 * 1024 * 1024

  var calls: [StubCall] { lock.withLock { _calls } }
  var port: UInt16 { listener.port?.rawValue ?? 0 }
  var url: String { "http://127.0.0.1:\(port)" }

  init(_ config: StubConfig, log: @escaping (StubCall) -> Void = { _ in }) throws {
    self.config = config; self.log = log
    let p = NWParameters.tcp
    p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)      // never reachable from the network
    listener = try NWListener(using: p)
  }

  func start() async throws {
    try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
      let once = Once()
      listener.stateUpdateHandler = { state in
        switch state {
        case .ready: if once.take() { c.resume() }
        case let .failed(e): if once.take() { c.resume(throwing: UnderstudyError("stubs", "the stub server could not start: \(e)")) }
        case .cancelled: if once.take() { c.resume(throwing: UnderstudyError("stubs", "the stub server was stopped")) }
        default: break
        }
      }
      listener.newConnectionHandler = { [weak self] in self?.accept($0) }
      listener.start(queue: queue)
    }
  }
  func stop() {
    listener.cancel()
    lock.withLock { defer { open = [:] }; return Array(open.values) }.forEach { $0.cancel() }
  }

  /// How often the app asked for this: `method` and `path` with `*`, as in a route.
  func count(_ method: String, _ path: String) -> Int {
    let r = StubConfig.Route(method: method.uppercased(), path: path)
    return calls.filter { r.matches($0.method, $0.path) }.count
  }

  private func accept(_ c: NWConnection) {
    lock.withLock { open[ObjectIdentifier(c)] = c }
    c.stateUpdateHandler = { [weak self, weak c] s in
      guard let self, let c else { return }
      switch s { case .failed, .cancelled: self.lock.withLock { self.open[ObjectIdentifier(c)] = nil }; default: break }
    }
    c.start(queue: queue)
    read(c, Data())
  }

  private func read(_ c: NWConnection, _ sofar: Data) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
      guard let self else { c.cancel(); return }
      var all = sofar
      if let data { all.append(data) }
      switch HTTPMessage.request(all) {
      case .complete(let r): Task { await self.answer(r, on: c) }
      case .invalid: self.send(c, 400, [:], Data())
      case .partial:
        if done || error != nil || all.count > Self.largest { c.cancel(); return }
        if all.range(of: Data("100-continue\r\n".utf8)) != nil, sofar.isEmpty { c.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .idempotent) }
        self.read(c, all)
      }
    }
  }

  private func answer(_ r: HTTPMessage, on c: NWConnection) async {
    let route: StubConfig.Route? = lock.withLock {
      for (i, x) in config.routes.enumerated() where x.matches(r.method, r.path) {
        if let t = x.times, used[i, default: 0] >= t { continue }
        used[i, default: 0] += 1
        return x
      }
      return nil
    }
    if let d = route?.delayMs, d > 0 { try? await Task.sleep(nanoseconds: UInt64(d) * 1_000_000) }
    func record(_ status: Int, _ by: String) {
      let call = StubCall(method: r.method, path: r.path, status: status, by: by)
      lock.withLock { _calls.append(call) }
      log(call)
    }
    if let route, !route.pass {
      if route.drop { record(0, "stub: \(route.name)"); c.cancel(); return }
      var h = route.headers
      if route.isJSON, !h.keys.contains(where: { $0.lowercased() == "content-type" }) { h["Content-Type"] = "application/json" }
      record(route.status, "stub: \(route.name)")
      send(c, route.status, h, r.method == "HEAD" ? Data() : route.body)
      return
    }
    guard let up = config.upstream else {
      record(404, "no route")
      send(c, 404, ["Content-Type": "application/json"], Data(#"{"error":"no stub route matches"}"#.utf8))
      return
    }
    let (status, headers, body, by) = await forward(r, to: up)
    record(status, by)
    send(c, status, headers, body)
  }

  private func forward(_ r: HTTPMessage, to up: URL) async -> (Int, [String: String], Data, String) {
    let base = up.absoluteString.hasSuffix("/") ? String(up.absoluteString.dropLast()) : up.absoluteString
    guard let url = URL(string: base + r.target) else { return (502, [:], Data(), "upstream: bad address") }
    if let why = Egress.refusal(.http, url.absoluteString, component: "Engine.StubServer") { return (502, [:], Data(), "upstream refused: \(why)") }
    var q = URLRequest(url: url, timeoutInterval: 30)
    q.httpMethod = r.method
    if !r.body.isEmpty { q.httpBody = r.body }
    for (k, v) in r.headers where !["host", "connection", "content-length", "transfer-encoding", "accept-encoding", "expect"].contains(k.lowercased()) { q.setValue(v, forHTTPHeaderField: k) }
    do {
      let (d, resp) = try await URLSession.shared.data(for: q, delegate: EgressRedirectGuard.current(.http, component: "Engine.StubServer"))
      let h = resp as? HTTPURLResponse
      var out: [String: String] = [:]
      for (k, v) in h?.allHeaderFields ?? [:] {
        guard let k = k as? String, let v = v as? String, !["content-encoding", "content-length", "transfer-encoding", "connection"].contains(k.lowercased()) else { continue }
        out[k] = v
      }
      return (h?.statusCode ?? 502, out, d, "upstream")
    } catch { return (502, [:], Data(), "upstream: \(error.localizedDescription)") }
  }

  private func send(_ c: NWConnection, _ status: Int, _ headers: [String: String], _ body: Data) {
    var head = "HTTP/1.1 \(status) \(HTTPURLResponse.localizedString(forStatusCode: status))\r\n"
    for (k, v) in headers where !["content-length", "connection"].contains(k.lowercased()) { head += "\(k): \(v)\r\n" }
    head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
    c.send(content: Data(head.utf8) + body, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
  }
}

private final class Once: @unchecked Sendable {
  private let lock = NSLock(); private var done = false
  func take() -> Bool { lock.withLock { defer { done = true }; return !done } }
}

/// The little of HTTP/1.1 that an app's request needs.
struct HTTPMessage {
  var method: String, target: String, headers: [(String, String)], body: Data
  /// Without the query, which can hold a token.
  var path: String { String(target.prefix { $0 != "?" }) }

  enum Parsed { case partial, invalid, complete(HTTPMessage) }

  static func request(_ data: Data) -> Parsed {
    let data = Data(data)
    guard let end = data.range(of: Data("\r\n\r\n".utf8)) else { return .partial }
    guard let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return .invalid }
    let lines = head.components(separatedBy: "\r\n"), first = lines[0].split(separator: " ")
    guard first.count == 3, first[2].hasPrefix("HTTP/1.") else { return .invalid }
    // A proxy-style request names the whole address.
    var target = String(first[1])
    if !target.hasPrefix("/") {
      guard let u = URLComponents(string: target), u.host != nil else { return .invalid }
      target = (u.percentEncodedPath.isEmpty ? "/" : u.percentEncodedPath) + (u.percentEncodedQuery.map { "?" + $0 } ?? "")
    }
    let headers = lines.dropFirst().compactMap { l -> (String, String)? in
      guard let i = l.firstIndex(of: ":") else { return nil }
      return (String(l[..<i]), l[l.index(after: i)...].trimmingCharacters(in: .whitespaces))
    }
    func header(_ n: String) -> String? { headers.first { $0.0.lowercased() == n }?.1 }
    var body = Data(data[end.upperBound...])
    if header("transfer-encoding")?.lowercased().contains("chunked") == true {
      guard let whole = unchunk(body) else { return .partial }
      body = whole
    } else {
      guard let n = Int(header("content-length") ?? "0"), n >= 0 else { return .invalid }
      if body.count < n { return .partial }
      body = body.prefix(n)
    }
    return .complete(HTTPMessage(method: String(first[0]).uppercased(), target: target, headers: headers, body: Data(body)))
  }

  /// Nil until the last chunk is there.
  private static func unchunk(_ d: Data) -> Data? {
    var rest = Data(d), out = Data()
    while let line = rest.range(of: Data("\r\n".utf8)) {
      let size = String(decoding: rest[..<line.lowerBound], as: UTF8.self).prefix { $0 != ";" }
      guard let n = Int(size.trimmingCharacters(in: .whitespaces), radix: 16), n >= 0 else { return nil }
      if n == 0 { return out }
      guard rest.distance(from: line.upperBound, to: rest.endIndex) >= n + 2 else { return nil }
      out.append(rest[line.upperBound..<(line.upperBound + n)])
      rest = Data(rest[(line.upperBound + n + 2)...])
    }
    return nil
  }
}
