// Optional export of the trace to an OTLP/HTTP collector: one JSON POST. Off unless an endpoint is given.
// Sending a trace is egress (step names, tool names, timings), so it follows the model policy.
import Foundation
import GovernanceKit
import UnderstudyCore

public enum OTelExport {
  public struct Refused: Error, CustomStringConvertible {
    public let description: String
  }

  /// `offline` never sends anything. `local` keeps data on this Mac, so only a loopback collector is allowed.
  /// Other policies (frontier, auto) already allow data to leave, so any http(s) endpoint is fine.
  public static func check(endpoint: String, policy: String) throws -> URL {
    guard let url = URL(string: endpoint), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
          let host = url.host, !host.isEmpty else {
      throw Refused(description: "--otlp-endpoint \(endpoint) is not an http(s) URL")
    }
    if policy == "offline" {
      throw Refused(description: "--otlp-endpoint is refused under the offline policy: sending a trace is network egress. Run with --policy local and a collector on this Mac, or drop the option.")
    }
    if policy == "local", !isLoopback(host) {
      throw Refused(description: "--otlp-endpoint \(host) is refused under the local policy: nothing may leave this Mac. Use a collector on localhost, or a policy that allows it.")
    }
    // Org policy lock: the collector's host must be in egressAllow (checked here without recording; `post` records).
    if let r = PolicyContext.gate?.decide(channel: .otlp, destination: url.absoluteString, component: "ReportKit.OTelExport"), r.decision == .blocked {
      throw Refused(description: "--otlp-endpoint is refused by the org policy: \(r.reason)")
    }
    return tracesURL(url)
  }

  /// OTLP/HTTP posts to `<base>/v1/traces`; a URL that already has a path is used as written.
  static func tracesURL(_ u: URL) -> URL {
    let p = u.path
    guard p.isEmpty || p == "/" else { return u }
    return u.appendingPathComponent("v1").appendingPathComponent("traces")
  }

  static func isLoopback(_ host: String) -> Bool {
    let h = host.lowercased()
    return h == "localhost" || h == "::1" || h == "[::1]" || h.hasPrefix("127.")
  }

  /// Returns the HTTP status; throws if the policy refuses, the collector did not answer, or it answered outside 2xx.
  @discardableResult
  public static func post(_ r: RunResult, to endpoint: String) async throws -> Int {
    try Egress.require(.otlp, endpoint, component: "ReportKit.OTelExport")     // recorded before anything else is decided
    let url = try check(endpoint: endpoint, policy: r.modelPolicy)
    var req = URLRequest(url: url, timeoutInterval: 10)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try OTelTrace.render(r)
    let (data, resp) = try await URLSession.shared.data(for: req, delegate: EgressRedirectGuard.current(.otlp, component: "ReportKit.OTelExport"))
    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
    guard (200..<300).contains(code) else {
      throw Refused(description: "collector at \(url.absoluteString) answered \(code): \(String(decoding: data.prefix(200), as: UTF8.self))")
    }
    return code
  }
}
