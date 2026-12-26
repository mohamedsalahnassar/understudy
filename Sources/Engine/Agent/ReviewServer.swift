// Serves one set of cases to the browser of this Mac, so that a person can decide about them. Loopback only, on a free
// port, and every request has to carry the token of the link.
import Foundation
import Network
import ReportKit
import UnderstudyCore

public final class ReviewServer: @unchecked Sendable {
  private let store: CaseStore
  private let token: String
  private let listener: NWListener
  private let queue = DispatchQueue(label: "review-server")
  public private(set) var url = ""

  public init(_ store: CaseStore) throws {
    self.store = store
    token = (0..<32).map { _ in String("abcdefghijkmnpqrstuvwxyz23456789".randomElement()!) }.joined()
    let p = NWParameters.tcp
    p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: p)
  }

  public func start() async throws {
    try await withCheckedThrowingContinuation { (k: CheckedContinuation<Void, Error>) in
      let once = Once()
      listener.stateUpdateHandler = { [weak self] s in
        switch s {
        case .ready: if once.first() { self?.url = "http://127.0.0.1:\(self?.listener.port?.rawValue ?? 0)/?t=\(self?.token ?? "")"; k.resume() }
        case .failed(let e): if once.first() { k.resume(throwing: UnderstudyError("review", "the review page could not be served: \(e)")) }
        default: break
        }
      }
      listener.newConnectionHandler = { [weak self] c in
        guard let self else { return c.cancel() }
        c.start(queue: self.queue)
        self.read(c, Data())
      }
      listener.start(queue: queue)
    }
  }
  public func stop() { listener.cancel() }

  private final class Once: @unchecked Sendable { private var done = false; func first() -> Bool { defer { done = true }; return !done } }
  private static let limit = 1_000_000

  private func read(_ c: NWConnection, _ so: Data) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, ended, error in
      guard let self, error == nil else { return c.cancel() }
      let all = so + (d ?? Data())
      if all.count > Self.limit { return self.answer(c, 413, "text/plain", Data("too much".utf8)) }
      if let r = Request(all) { return self.handle(c, r) }
      if ended { return c.cancel() }
      self.read(c, all)
    }
  }

  struct Request {
    var method: String, path: String, query: [String: String], headers: [String: String], body: Data
    /// Nil until the whole request is there.
    init?(_ d: Data) {
      guard let end = d.range(of: Data("\r\n\r\n".utf8)), let head = String(data: d[..<end.lowerBound], encoding: .utf8) else { return nil }
      let lines = head.components(separatedBy: "\r\n"), first = lines[0].split(separator: " ").map(String.init)
      headers = Dictionary(lines.dropFirst().compactMap { l in
        l.firstIndex(of: ":").map { (l[..<$0].lowercased(), l[l.index(after: $0)...].trimmingCharacters(in: .whitespaces)) }
      }, uniquingKeysWith: { a, _ in a })
      let length = max(0, Int(headers["content-length"] ?? "0") ?? 0)
      guard d.distance(from: end.upperBound, to: d.endIndex) >= length else { return nil }
      body = Data(d[end.upperBound...].prefix(length))
      method = first.first ?? ""
      let u = URLComponents(string: first.count > 1 ? first[1] : "/")
      path = u?.path ?? "/"
      query = Dictionary((u?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
    }
  }

  private func handle(_ c: NWConnection, _ r: Request) {
    let (code, type, body) = respond(r)
    answer(c, code, type, body)
  }

  func respond(_ r: Request) -> (Int, String, Data) {
    func text(_ code: Int, _ s: String) -> (Int, String, Data) { (code, "text/plain; charset=utf-8", Data(s.utf8)) }
    // Another site's name pointed at this address gets nothing, and neither does anyone without the link.
    guard r.headers["host"]?.hasPrefix("127.0.0.1:") == true, r.query["t"] == token else { return text(403, "Open the link that Understudy gave you.") }
    do {
      func state(_ s: CaseSet) throws -> (Int, String, Data) { (200, "application/json", try EngineJSON.encoder().encode(s)) }
      switch (r.method, r.path) {
      case ("GET", "/"):
        let set = try store.load()
        return (200, "text/html; charset=utf-8", Data(CaseReviewPage.html(title: "\(set.app) test cases", state: String(decoding: try EngineJSON.encoder().encode(set), as: UTF8.self), live: true).utf8))
      case ("GET", "/state"): return try state(try store.load())
      case ("GET", let p) where p.hasPrefix("/screens/"):
        let name = String(p.dropFirst("/screens/".count))
        guard name.range(of: #"^[A-Za-z0-9_-]+\.png$"#, options: .regularExpression) != nil,
              let d = try? Data(contentsOf: store.folder.appendingPathComponent("screens").appendingPathComponent(name)) else { return text(404, "no such picture") }
        return (200, "image/png", d)
      case ("POST", "/case"): return try state(try store.apply(EngineJSON.decoder().decode(CaseStore.Edit.self, from: r.body)))
      case ("POST", "/done"):
        if let missing = try store.finishReview() { return text(409, missing) }
        return try state(try store.load())
      default: return text(404, "nothing here")
      }
    } catch { return text(400, "\(error)") }
  }

  private func answer(_ c: NWConnection, _ code: Int, _ type: String, _ body: Data) {
    let head = "HTTP/1.1 \(code) \(code == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\n"
      + "X-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
    c.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in c.cancel() })
  }

  /// Serves until Done is pressed (true) or the time is up (false).
  public static func waitForDone(_ store: CaseStore, seconds: Double) async throws -> Bool {
    let end = Clock.monoMs() + seconds * 1000
    while Clock.monoMs() < end {
      if try store.load().reviewedAt != nil { return true }
      try await Task.sleep(nanoseconds: 500_000_000)
    }
    return try store.load().reviewedAt != nil
  }
}
