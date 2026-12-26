// Client for sidecar/server.py (local MLX models). Starts the server on demand on 127.0.0.1 and reuses
// only its own child. The server keeps both models on Macs with 16 GB or more, else one, and exits by itself after a while without requests.
import CryptoKit
import Foundation
import GovernanceKit
import UnderstudyCore

/// Environment overrides, prefixed with the CLI name so a rebrand renames them too (UNDERSTUDY_PYTHON, …).
enum ModelEnv {
  // Only runtime paths, locale and local model configuration cross the process boundary.
  static func child(_ environment: [String: String]) -> [String: String] {
    let allowed: Set<String> = ["PATH", "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE",
                                "CODEX_HOME", "HF_HOME", "HF_HUB_CACHE", "XDG_CACHE_HOME",
                                "SIDECAR_TREE_MODEL", "SIDECAR_VISION_MODEL", "SIDECAR_CONSTRAIN", "SIDECAR_IDLE_EXIT", "SIDECAR_KEEP_MODELS"]
    return environment.filter { allowed.contains($0.key) }
  }

  static func name(_ suffix: String) -> String {
    Brand.cliName.uppercased().replacingOccurrences(of: "-", with: "_") + "_" + suffix
  }
  static func value(_ suffix: String, in env: [String: String]) -> String? {
    env[name(suffix)].flatMap { $0.isEmpty ? nil : $0 }
  }
}

public struct SidecarHealth: Codable, Sendable {
  public var ok: Bool
  public var service: String?
  public var pid: Int?
  public var loadedModel: String?
  public var treeModel: String?
  public var visionModel: String?
  enum CodingKeys: String, CodingKey {
    case ok, service, pid
    case loadedModel = "loaded_model", treeModel = "tree_model", visionModel = "vision_model"
  }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

public final class MLXSidecar: @unchecked Sendable {
  public static let shared = MLXSidecar()

  static let serviceName = "model-sidecar"
  static let treeModelName = "Qwen3-VL-2B-Instruct-4bit"
  static let visionModelName = "MAI-UI-2B-4bit"

  /// 8765 unless something else is asked for. When another run on this Mac has its server there, this one takes a free port.
  public var port: Int { lock.withLock { currentPort } }
  private var currentPort: Int
  private let mayMove: Bool
  private let environment: [String: String]
  private let session: URLSession
  private let lock = NSLock()
  private var token = UUID().uuidString
  var launchToken: String { lock.withLock { token } }
  private var process: Process?
  private var starting: Task<Void, Error>?
  private var warming = false

  /// `session` is injectable so tests can answer requests without a server.
  public init(port: Int? = nil, environment: [String: String] = ProcessInfo.processInfo.environment,
              session: URLSession? = nil) {
    self.environment = environment
    let asked = port ?? ModelEnv.value("SIDECAR_PORT", in: environment).flatMap(Int.init)
    currentPort = asked ?? Self.usualPort; mayMove = asked == nil
    if let session {
      self.session = session
    } else {
      let c = URLSessionConfiguration.ephemeral
      c.connectionProxyDictionary = [:]           // localhost must never go through a system proxy
      c.timeoutIntervalForResource = 120
      self.session = URLSession(configuration: c)
    }
  }

  public var treeDecider: StepDecider { MLXTreeDecider(sidecar: self) }
  public var visionGrounder: VisionGrounder { MLXVisionGrounder(sidecar: self) }
  public var judge: AssertionJudge { MLXJudge(sidecar: self) }

  // MARK: - Locations

  private var supportDir: URL {
    FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent("Library/Application Support").appendingPathComponent(Brand.supportDirName)
  }

  public var pythonPath: String {
    ModelEnv.value("PYTHON", in: environment) ?? supportDir.appendingPathComponent("venv/bin/python").path
  }

  /// Override, then the app bundle, then the repo this binary was built from. Never the current directory:
  /// that is the user's project, and a script found there must not be executed.
  public var scriptPath: String? {
    if let p = ModelEnv.value("SIDECAR", in: environment) { return p }
    let fm = FileManager.default
    if let r = Bundle.main.resourceURL {
      let p = r.appendingPathComponent("sidecar/server.py").path
      if fm.fileExists(atPath: p) { return p }
    }
    var roots: [URL] = []
    if var dir = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent() {
      for _ in 0..<6 { roots.append(dir); dir = dir.deletingLastPathComponent() }
    }
    roots.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent())
    return roots.map { $0.appendingPathComponent("sidecar/server.py").path }.first { fm.fileExists(atPath: $0) }
  }

  // MARK: - Lifecycle

  private var base: URL { URL(string: "http://127.0.0.1:\(port)")! }

  // A listener on the configured port must prove knowledge of the launch secret before receiving a model request.
  // The secret itself never crosses HTTP, even when another process answers /health.
  static func proof(_ token: String, _ prefix: String, body: Data = Data()) -> String {
    let key = SymmetricKey(data: Data(token.utf8))
    return HMAC<SHA256>.authenticationCode(for: Data(prefix.utf8) + body, using: key)
      .map { String(format: "%02x", $0) }.joined()
  }

  private func send(_ original: URLRequest) async throws -> (Data, URLResponse) {
    try Egress.require(.http, original.url?.absoluteString ?? "", component: "ModelKit.MLXSidecar")
    var request = original
    let nonce = UUID().uuidString, secret = launchToken
    let proof = Self.proof(secret, "request:\(nonce):\(request.httpMethod ?? "GET"):\(request.url!.path)")
    request.setValue(nonce, forHTTPHeaderField: "X-Sidecar-Nonce")
    request.setValue("Bearer " + proof, forHTTPHeaderField: "Authorization")
    let (data, response) = try await session.data(for: request, delegate: NoRedirects())
    guard let http = response as? HTTPURLResponse, http.url == original.url,
          http.value(forHTTPHeaderField: "X-Sidecar-Proof") == Self.proof(secret, "response:\(nonce):\(http.statusCode):", body: data)
    else { throw UnderstudyError("sidecar", "unauthenticated sidecar response") }
    return (data, response)
  }

  public func health() async -> SidecarHealth? {
    var request = URLRequest(url: base.appendingPathComponent("health"))
    request.timeoutInterval = 2
    guard let (data, response) = try? await send(request),
          (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
    return try? JSONDecoder().decode(SidecarHealth.self, from: data)
  }

  public func ensureRunning() async throws {
    let task: Task<Void, Error> = lock.withLock {
      if let starting { return starting }
      let t = Task { try await self.start() }
      starting = t
      return t
    }
    defer { lock.withLock { if starting == task { starting = nil } } }
    try await task.value
  }

  static let usualPort = 8765

  /// Whether a server could listen there now. 0 asks the system for a free port. Returns the port, or nil if it is taken.
  static func free(_ port: Int) -> Int? {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var yes: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var a = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
    a.sin_len = UInt8(size); a.sin_family = sa_family_t(AF_INET); a.sin_port = in_port_t(UInt16(port)).bigEndian; a.sin_addr.s_addr = inet_addr("127.0.0.1")
    return withUnsafeMutablePointer(to: &a) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0 }
    } ? Int(UInt16(bigEndian: a.sin_port)) : nil
  }

  private func start() async throws {
    do { try await launch() } catch {
      // Two runs that start together both find the usual port free, and one of them loses it.
      guard mayMove, lock.withLock({ process?.isRunning != true && currentPort == Self.usualPort }), Self.free(Self.usualPort) == nil else { throw error }
      try await launch()
    }
  }

  private func launch() async throws {
    // Org policy lock: local models (starting or reusing the server) only when the cap is local or above.
    try Egress.require(.process, PolicyEgressGate.sidecar, component: "ModelKit.MLXSidecar")
    if let h = await health() {
      guard h.ok, h.service == Self.serviceName else {
        throw UnderstudyError("sidecar", "port \(port) is in use by something that is not the model sidecar")
      }
      return
    }
    guard FileManager.default.isExecutableFile(atPath: pythonPath) else {
      throw UnderstudyError("sidecar", "no Python at \(pythonPath); run scripts/setup-models.sh or set \(ModelEnv.name("PYTHON"))")
    }
    guard let script = scriptPath, FileManager.default.fileExists(atPath: script) else {
      throw UnderstudyError("sidecar", "server.py not found; set \(ModelEnv.name("SIDECAR"))")
    }
    if lock.withLock({ process?.isRunning == true }) {
      throw UnderstudyError("sidecar", "the existing child did not authenticate")
    }
    if mayMove, Self.free(port) == nil, let other = Self.free(0) { lock.withLock { currentPort = other } }
    let log = try openLog()
    let p = Process()
    p.executableURL = URL(fileURLWithPath: pythonPath)
    p.arguments = ["-I", script, "--port", String(port)]
    var env = ModelEnv.child(environment)
    env["SIDECAR_TOKEN"] = lock.withLock { token = UUID().uuidString; return token }
    env["SIDECAR_PARENT"] = String(getpid())
    env["SIDECAR_SUPPORT_DIR"] = supportDir.path
    p.environment = env
    p.standardInput = FileHandle.nullDevice
    p.standardOutput = log.handle      // a file, not a pipe: the server may outlive this process
    p.standardError = log.handle
    try p.run()
    try? log.handle.close()
    lock.withLock { process = p }

    let deadline = Clock.monoMs() + 30_000
    while Clock.monoMs() < deadline {
      if let h = await health(), h.ok, h.service == Self.serviceName { return }
      if !p.isRunning {
        throw UnderstudyError("sidecar", "the server exited with status \(p.terminationStatus); see \(log.path)")
      }
      try await Task.sleep(nanoseconds: 100_000_000)
    }
    stop()
    throw UnderstudyError("sidecar", "the server did not answer /health within 30 s; see \(log.path)")
  }

  private func openLog() throws -> (handle: FileHandle, path: String) {
    let fm = FileManager.default
    try fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
    let url = supportDir.appendingPathComponent("sidecar.log")
    let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
    if size == nil || size! > 2_000_000 { fm.createFile(atPath: url.path, contents: nil) }
    let handle = try FileHandle(forWritingTo: url)
    try handle.seekToEnd()
    return (handle, url.path)
  }

  /// Stops the server this process started. A server that was already running is left alone.
  public func stop() {
    let p: Process? = lock.withLock { defer { process = nil }; return process }
    guard let p, p.isRunning else { return }
    p.terminate()
    let grace = DispatchTime.now() + 2
    while p.isRunning && DispatchTime.now() < grace { Thread.sleep(forTimeInterval: 0.025) }
    if p.isRunning {
      kill(p.processIdentifier, SIGKILL)
      let deadline = DispatchTime.now() + 2
      while p.isRunning && DispatchTime.now() < deadline { Thread.sleep(forTimeInterval: 0.025) }
    }
  }

  // MARK: - Requests

  /// Loads the vision model, and the tree model if both fit, and runs each once, so that the first step that needs one
  /// doesn't wait for that.
  public func warmUp() async throws {
    guard lock.withLock({ if warming { return false }; warming = true; return true }) else { return }
    defer { lock.withLock { warming = false } }
    struct Answer: Decodable { var loaded: [String] }
    let _: Answer = try await send("warm", [:], timeout: 90)
  }

  func post<Response: Decodable>(_ path: String, _ body: [String: Any], timeout: Double) async throws -> Response {
    // The server does one thing at a time. Waiting here keeps the warm-up out of the request's own time limit.
    while lock.withLock({ warming }) { try await Task.sleep(nanoseconds: 20_000_000) }
    return try await send(path, body, timeout: timeout)
  }

  private func send<Response: Decodable>(_ path: String, _ body: [String: Any], timeout: Double) async throws -> Response {
    try await ensureRunning()
    var request = URLRequest(url: base.appendingPathComponent(path))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.timeoutInterval = timeout
    request.httpBody = try JSONSerialization.data(withJSONObject: body)
    let data: Data, response: URLResponse
    do {
      (data, response) = try await send(request)
    } catch let e as URLError where e.code == .timedOut {
      throw UnderstudyError("sidecar-timeout", "/\(path) took more than \(Int(timeout)) s")
    }
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else {
      let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
      throw UnderstudyError("sidecar", "/\(path) answered \(status): \(message ?? "no message")")
    }
    return try JSONDecoder().decode(Response.self, from: data)
  }
}

// MARK: - Lanes

struct TreeResponse: Decodable {
  var action: String
  var ref: String?
  var text: String?
}

/// Model answer -> intent. Refs are checked against the tree the model saw.
func intent(from r: TreeResponse, _ ctx: StepContext) -> StepIntent {
  let ref = r.ref.map { $0.hasPrefix("@") ? String($0.dropFirst()) : $0 }
  let element = ref.flatMap { ctx.tree.element($0) }
  func misfit(_ e: UIElement, typing text: String? = nil) -> StepIntent? {
    let step = text.map { TargetCheck.withoutTypedText(ctx.step.text, $0) } ?? ctx.step.text
    let name = [e.label, e.identifier].compactMap { $0 }.joined(separator: " ")
    return TargetCheck.fits(step: step, name: name) ? nil : .unsupported(reason: "the target does not seem to be on screen (the model picked \"\(name)\")")
  }
  switch r.action {
  case "tap":
    guard let e = element else { return .unsupported(reason: "the model named no element on this screen") }
    if let no = misfit(e) { return no }
    return .act([PlannedAction(kind: .tap, ref: e.ref, identifier: e.identifier, label: e.label)])
  case "type":
    guard let e = element, let text = r.text else { return .unsupported(reason: "the model did not say what to type where") }
    if let no = misfit(e, typing: text) { return no }
    return .act([PlannedAction(kind: .type, ref: e.ref, identifier: e.identifier, label: e.label, text: text)])
  case "scroll":
    guard let direction = r.text, ["up", "down", "left", "right"].contains(direction) else {
      return .unsupported(reason: "no scroll direction")
    }
    let swipe = ctx.step.text.range(of: "swipe", options: .caseInsensitive) != nil
    return .act([PlannedAction(kind: swipe ? .swipe : .scroll, text: direction)])
  case "assert":
    return .assert(Assertion(kind: .freeform, statement: ctx.step.text))
  default:
    return .unsupported(reason: "the model found nothing to do")
  }
}

struct MLXTreeDecider: StepDecider {
  let sidecar: MLXSidecar
  var name: String { "mlx:\(MLXSidecar.treeModelName)" }

  func decide(_ ctx: StepContext) async throws -> (StepIntent, ModelUsage) {
    var notes = ctx.meta.notes ?? ""
    if !ctx.meta.data.isEmpty {
      // Lets "I enter my email address" find the value. Secrets arrive here already replaced by tokens.
      notes = "Test data: " + ctx.meta.data.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        .joined(separator: ", ") + "\n" + notes
    }
    var body: [String: Any] = ["step": ctx.step.text, "tree_text": ctx.tree.compactText(), "history": ctx.history]
    if !notes.isEmpty { body["notes"] = notes }
    let started = Clock.monoMs()
    let response: TreeResponse = try await sidecar.post("tree", body, timeout: 20)
    let usage = ModelUsage(provider: name, lane: .tree, latencyMs: Clock.monoMs() - started)
    return (intent(from: response, ctx), usage)
  }
}

/// Pixels of the screenshot -> device points; nil when the point falls outside the screen.
func devicePoint(x: Double, y: Double, _ shot: Screenshot, _ screen: Point) -> Point? {
  let scale = shot.scale > 0 ? shot.scale : (screen.x > 0 ? Double(shot.pixelWidth) / screen.x : 1)
  let p = Point(x: x / scale, y: y / scale)
  guard p.x >= 0, p.y >= 0, screen.x <= 0 || p.x <= screen.x, screen.y <= 0 || p.y <= screen.y else { return nil }
  return p
}

struct MLXVisionGrounder: VisionGrounder {
  let sidecar: MLXSidecar
  var name: String { "mlx:\(MLXSidecar.visionModelName)" }

  struct Response: Decodable { var x: Double?; var y: Double? }

  func ground(instruction: String, screenshot: Screenshot, screenSize: Point) async throws -> (Point?, ModelUsage) {
    let body: [String: Any] = ["instruction": instruction, "image_b64": screenshot.png.base64EncodedString(),
                               "width": screenshot.pixelWidth, "height": screenshot.pixelHeight]
    let started = Clock.monoMs()
    let r: Response = try await sidecar.post("ground", body, timeout: 30)
    let usage = ModelUsage(provider: name, lane: .vision, latencyMs: Clock.monoMs() - started)
    guard let x = r.x, let y = r.y else { return (nil, usage) }
    return (devicePoint(x: x, y: y, screenshot, screenSize), usage)
  }

  struct Visible: Decodable { var visible: Bool }

  func confirms(_ usage: ModelUsage, instruction: String, screenshot: Screenshot) async throws -> (Bool, ModelUsage)? {
    guard usage.provider == name else { return nil }
    let started = Clock.monoMs()
    let r: Visible = try await sidecar.post("visible", ["step": instruction, "image_b64": screenshot.png.base64EncodedString()], timeout: 30)
    return (r.visible, ModelUsage(provider: name, lane: .vision, latencyMs: Clock.monoMs() - started))
  }
}

struct MLXJudge: AssertionJudge {
  let sidecar: MLXSidecar
  var name: String { "mlx:\(MLXSidecar.treeModelName)" }

  struct Response: Decodable { var passed: Bool; var reason: String? }

  func judge(_ assertion: Assertion, tree: UITree, screenshot: Screenshot?) async throws -> (Verdict, ModelUsage) {
    var body: [String: Any] = ["statement": assertion.statement, "tree_text": tree.compactText()]
    if let screenshot { body["image_b64"] = screenshot.png.base64EncodedString() }
    let started = Clock.monoMs()
    let r: Response = try await sidecar.post("judge", body, timeout: 30)
    let usage = ModelUsage(provider: name, lane: .judge, latencyMs: Clock.monoMs() - started)
    return (Verdict(passed: r.passed, reason: r.reason ?? ""), usage)
  }
}
