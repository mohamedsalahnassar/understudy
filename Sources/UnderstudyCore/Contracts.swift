// UnderstudyCore — the shared contract. Every module codes against these types.
// They are also what result.json holds, so change them additively (new optional fields) and note it in CHANGELOG.md.
import Foundation

// MARK: - Geometry

public struct Rect: Codable, Hashable, Sendable {
  public var x: Double, y: Double, width: Double, height: Double
  public init(x: Double, y: Double, width: Double, height: Double) {
    self.x = x; self.y = y; self.width = width; self.height = height
  }
  public var midX: Double { x + width / 2 }
  public var midY: Double { y + height / 2 }
  public func contains(_ p: Point) -> Bool { p.x >= x && p.x <= x + width && p.y >= y && p.y <= y + height }
}

/// A point in DEVICE points (iOS points / Android dp-scaled px as reported by the driver), origin top-left of the device screen.
public struct Point: Codable, Hashable, Sendable {
  public var x: Double, y: Double
  public init(x: Double, y: Double) { self.x = x; self.y = y }
}

// MARK: - UI tree

public enum Platform: String, Codable, Sendable { case ios, android }

/// One accessibility element, normalised across platforms. `ref` is stable only within one snapshot ("e12").
public struct UIElement: Codable, Hashable, Sendable {
  public var ref: String
  public var role: String            // normalised: button, text, textField, secureTextField, image, cell, switch, tab, link, other
  public var label: String?          // accessibility label / content-desc / visible text
  public var identifier: String?     // accessibilityIdentifier / resource-id / testID
  public var value: String?
  public var frame: Rect             // device points
  public var enabled: Bool
  public var children: [String]      // refs
  public init(ref: String, role: String, label: String? = nil, identifier: String? = nil, value: String? = nil,
              frame: Rect, enabled: Bool = true, children: [String] = []) {
    self.ref = ref; self.role = role; self.label = label; self.identifier = identifier; self.value = value
    self.frame = frame; self.enabled = enabled; self.children = children
  }
}

/// Why a screen that was read is not the app under test.
public enum AppAbsence: String, Codable, Sendable {
  case notRunning        // it crashed, or something closed it
  case inBackground      // it runs, but something else is in front
}

public struct UITree: Codable, Sendable {
  public var platform: Platform
  public var screenSize: Point       // device points (width, height)
  public var elements: [UIElement]   // flattened, document order
  public var capturedAtMs: Double
  public var captureMs: Double       // how long the snapshot took
  /// Set when the elements are not the app's. Nil when they are, when a system prompt lies over it, and when the driver can't say.
  public var absence: AppAbsence?
  public init(platform: Platform, screenSize: Point, elements: [UIElement], capturedAtMs: Double, captureMs: Double, absence: AppAbsence? = nil) {
    self.platform = platform; self.screenSize = screenSize; self.elements = elements
    self.capturedAtMs = capturedAtMs; self.captureMs = captureMs; self.absence = absence
  }
  public func element(_ ref: String) -> UIElement? { elements.first { $0.ref == ref } }
  /// Compact text form fed to tree deciders, one element per line: `@e7 button "Login" id=button-LOGIN`.
  public func compactText(maxElements: Int = 120) -> String {
    elements.prefix(maxElements).map { e in
      var s = "@\(e.ref) \(e.role)"
      if let l = e.label, !l.isEmpty { s += " \"\(l)\"" }
      if let i = e.identifier, !i.isEmpty { s += " id=\(i)" }
      if let v = e.value, !v.isEmpty { s += " value=\"\(v)\"" }
      if !e.enabled { s += " disabled" }
      return s
    }.joined(separator: "\n")
  }
  /// A coarse, label-based signature of the screen used to key decision memory.
  public func signature() -> String {
    let parts = elements.compactMap { e -> String? in
      guard e.role != "other" else { return nil }
      return "\(e.role):\(e.identifier ?? e.label ?? "")"
    }.sorted()
    var h: UInt64 = 1469598103934665603
    for b in parts.joined(separator: "|").utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
    return String(h, radix: 16)
  }
}

public struct Screenshot: Sendable {
  public var png: Data
  public var pixelWidth: Int, pixelHeight: Int
  public var scale: Double           // pixels per device point
  public var captureMs: Double
  public init(png: Data, pixelWidth: Int, pixelHeight: Int, scale: Double, captureMs: Double) {
    self.png = png; self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight; self.scale = scale; self.captureMs = captureMs
  }
}

// MARK: - Device

public struct DeviceInfo: Codable, Hashable, Sendable {
  public var id: String              // simulator UDID / adb serial
  public var name: String
  public var platform: Platform
  public var osVersion: String
  public var state: String           // booted, shutdown, …
  public init(id: String, name: String, platform: Platform, osVersion: String, state: String) {
    self.id = id; self.name = name; self.platform = platform; self.osVersion = osVersion; self.state = state
  }
}

public enum DeviceAction: Codable, Hashable, Sendable {
  case tapElement(ref: String)
  case tapPoint(Point)
  case longPress(ref: String)
  /// Sideways across the row the element stands in. On iOS far enough to show the row's buttons, not to set one off.
  case swipeRow(ref: String, direction: String)  // left, right
  case typeText(ref: String?, text: String)   // ref nil = focused element
  case clearText(ref: String)
  case swipe(from: Point, to: Point, durationMs: Int)
  case scroll(direction: String)              // up, down, left, right
  case pressKey(String)                       // return, back, home
  case wait(ms: Int)
}

/// Result of one injected action, with timing for the latency report.
public struct ActionOutcome: Codable, Sendable {
  /// The channel of a tap whose press was accepted and changed nothing, and which was then done as a touch.
  public static let touchedAfterPress = "ax-press, xctest-tap"
  public var ok: Bool
  public var channel: String         // e.g. "ax-press", "ax-setvalue", "xctest", "adb-input"
  public var injectMs: Double
  public var settleMs: Double?       // time until the screen was quiet, if measured
  public var error: String?
  public init(ok: Bool, channel: String, injectMs: Double, settleMs: Double? = nil, error: String? = nil) {
    self.ok = ok; self.channel = channel; self.injectMs = injectMs; self.settleMs = settleMs; self.error = error
  }
}

/// What the system wrote down when the app crashed.
public struct CrashReport: Sendable {
  public var summary: String     // the reason, in one line
  public var text: String        // the whole report
  public var fileExtension: String
  public init(summary: String, text: String, fileExtension: String) { self.summary = summary; self.text = text; self.fileExtension = fileExtension }
}

public protocol DeviceDriver: AnyObject, Sendable {
  var info: DeviceInfo { get }
  func launch(appId: String, resetState: Bool, arguments: [String]) async throws
  func terminate(appId: String) async throws
  func snapshot() async throws -> UITree
  func screenshot() async throws -> Screenshot
  func perform(_ action: DeviceAction, in tree: UITree?) async throws -> ActionOutcome
  /// Blocks until the screen is visually quiet for `quietMs` or `timeoutMs` passes. Returns elapsed ms.
  func waitForSettle(quietMs: Int, timeoutMs: Int) async throws -> Double
  /// Launch with environment variables for the app (iOS: `SIMCTL_CHILD_` variables; Android: best effort).
  func launch(appId: String, resetState: Bool, arguments: [String], environment: [String: String]) async throws
  /// Open a URL (deep link) on the device. Drivers that can't throw "not supported".
  func openURL(_ url: String) async throws
  /// The app in front, when the platform can say; nil when it can't.
  func foregroundApp() async -> String?
  /// The app whose permission prompt is in front, when the platform can say for certain; nil otherwise.
  func permissionRequester() async -> String?
  /// What the system calls an app in its prompts, when the platform can say.
  func appName(_ appId: String) async -> String?
  /// The report of a crash since the latest launch. It may wait some seconds for it; nil when there is none or the driver can't get it.
  func crashReport(_ appId: String) async -> CrashReport?
}

public extension DeviceDriver {
  func launch(appId: String, resetState: Bool, arguments: [String], environment: [String: String]) async throws {
    try await launch(appId: appId, resetState: resetState, arguments: arguments)
  }
  func openURL(_ url: String) async throws {
    throw UnderstudyError("device.unsupported", "\(info.name) cannot open URLs: not supported by this driver")
  }
  func foregroundApp() async -> String? { nil }
  func permissionRequester() async -> String? { nil }
  func appName(_ appId: String) async -> String? { nil }
  func crashReport(_ appId: String) async -> CrashReport? { nil }
}

public protocol DeviceProvider: Sendable {
  func listDevices() async throws -> [DeviceInfo]
  func driver(for deviceId: String) async throws -> DeviceDriver
}

// MARK: - Playbook (parsed form)

public enum StepKeyword: String, Codable, Sendable { case given, when, then, and, but, star = "*" }

public struct PlaybookStep: Codable, Hashable, Sendable {
  public var keyword: StepKeyword
  public var effectiveKeyword: StepKeyword  // And/But resolved to the preceding Given/When/Then
  public var text: String                    // with <placeholders> already substituted for outline rows
  public var line: Int
  public var docString: String?
  public var dataTable: [[String]]?
  public init(keyword: StepKeyword, effectiveKeyword: StepKeyword, text: String, line: Int,
              docString: String? = nil, dataTable: [[String]]? = nil) {
    self.keyword = keyword; self.effectiveKeyword = effectiveKeyword; self.text = text; self.line = line
    self.docString = docString; self.dataTable = dataTable
  }
}

public struct PlaybookScenario: Codable, Hashable, Sendable {
  public var name: String               // outline rows get " [row N]" appended
  public var tags: [String]
  public var line: Int
  public var steps: [PlaybookStep]      // background steps prepended
  public var examples: [String: String]? // The Examples row of an outline scenario (column -> value), for `<name>` in front-matter
  public init(name: String, tags: [String], line: Int, steps: [PlaybookStep]) {
    self.name = name; self.tags = tags; self.line = line; self.steps = steps
  }
}

/// Typed front-matter. Unknown keys are kept in `extra` (JSON-encoded) so nothing is lost.
public struct PlaybookMeta: Codable, Hashable, Sendable {
  public var id: String
  public var title: String?
  public var app: [String: String]      // platform -> bundle id / package, e.g. ["ios": "org.wdiodemoapp"]
  public var platforms: [Platform]
  public var tags: [String]
  public var requires: [String]
  public var provides: [String]
  public var data: [String: String]     // test data; values may be secret refs like "secret:keychain/wdio-password"
  public var notes: String?             // the "Notes for the agent" section, verbatim
  public var source: String?            // provenance for imported playbooks
  public var extra: [String: String]
  public var invalidates: [String]?     // Predicates this playbook makes false (e.g. "cart.items == 0" after checkout)
  public var setup: [ToolInvocation]?   // Tool calls before the steps; a failure skips the body (blocked), teardown still runs
  public var teardown: [ToolInvocation]? // Tool calls that always run after the playbook
  public var assertions: [String: TypedAssertion]?  // Typed checks referenced from steps as `[id]`
  public var launchArguments: [String]? // Front-matter `launch: { args: [...] }`, passed to the app at launch
  public var launchEnvironment: [String: String]?  // Front-matter `launch: { env: {...} }`
  public var env: String?               // Environment profile in .suite/tools.yaml (e.g. "staging")
  public var toolsPrefer: [String]?     // Front-matter `tools: { prefer: [...] }`, ranking hints for tool search
  public var toolsStrict: Bool?         // Front-matter `tools: { strict: true }`: only `prefer` tools may be called
  public init(id: String, title: String? = nil, app: [String: String] = [:], platforms: [Platform] = [],
              tags: [String] = [], requires: [String] = [], provides: [String] = [], data: [String: String] = [:],
              notes: String? = nil, source: String? = nil, extra: [String: String] = [:]) {
    self.id = id; self.title = title; self.app = app; self.platforms = platforms; self.tags = tags
    self.requires = requires; self.provides = provides; self.data = data; self.notes = notes; self.source = source; self.extra = extra
  }
}

public struct Playbook: Codable, Hashable, Sendable {
  public var path: String
  public var meta: PlaybookMeta
  public var featureName: String
  public var featureDescription: String?
  public var scenarios: [PlaybookScenario]
  public init(path: String, meta: PlaybookMeta, featureName: String, featureDescription: String? = nil, scenarios: [PlaybookScenario]) {
    self.path = path; self.meta = meta; self.featureName = featureName; self.featureDescription = featureDescription; self.scenarios = scenarios
  }
}

// MARK: - Models / lanes

public enum Lane: String, Codable, Sendable, CaseIterable {
  case memory = "L0"      // decision memory replay, no model
  case heuristic = "L0h"  // deterministic label/id matching, no model
  case tree = "L1"        // text model over the compact UI tree
  case vision = "L2"      // GUI VLM grounding on a screenshot
  case judge = "L3"       // yes/no assertion judge
  case planner = "L4"     // multi-step reasoning
}

/// What a decider wants the device to do for one step (or that the step is an assertion).
public enum StepIntent: Codable, Hashable, Sendable {
  case act([PlannedAction])
  case assert(Assertion)
  case unsupported(reason: String)
}

public struct PlannedAction: Codable, Hashable, Sendable {
  public enum Kind: String, Codable, Sendable { case tap, longPress, swipeRow, type, clear, swipe, scroll, pressKey, wait, launch }
  public var kind: Kind
  /// Element locator resolved against the CURRENT tree. Memory stores `identifier`/`label`, never refs.
  public var ref: String?
  public var identifier: String?
  public var label: String?
  public var point: Point?
  public var text: String?
  public init(kind: Kind, ref: String? = nil, identifier: String? = nil, label: String? = nil, point: Point? = nil, text: String? = nil) {
    self.kind = kind; self.ref = ref; self.identifier = identifier; self.label = label; self.point = point; self.text = text
  }
}

public struct Assertion: Codable, Hashable, Sendable {
  public enum Kind: String, Codable, Sendable { case visible, notVisible, textEquals, textContains, screen, freeform }
  public var kind: Kind
  public var target: String?     // label / identifier / text to look for
  public var expected: String?
  public var statement: String   // the original natural-language step
  public init(kind: Kind, target: String? = nil, expected: String? = nil, statement: String) {
    self.kind = kind; self.target = target; self.expected = expected; self.statement = statement
  }
}

public struct ModelUsage: Codable, Sendable {
  public var provider: String    // "heuristic", "mlx:Qwen3-VL-2B-Instruct-4bit", "codex:gpt-6.3-astra", "apple-fm"
  public var lane: Lane
  public var latencyMs: Double
  public var promptTokens: Int?
  public var outputTokens: Int?
  public init(provider: String, lane: Lane, latencyMs: Double, promptTokens: Int? = nil, outputTokens: Int? = nil) {
    self.provider = provider; self.lane = lane; self.latencyMs = latencyMs; self.promptTokens = promptTokens; self.outputTokens = outputTokens
  }
}

public struct StepContext: Sendable {
  public var step: PlaybookStep
  public var scenario: String
  public var meta: PlaybookMeta
  public var tree: UITree
  public var screenshot: Screenshot?
  public var history: [String]          // previous step texts, oldest first
  public init(step: PlaybookStep, scenario: String, meta: PlaybookMeta, tree: UITree, screenshot: Screenshot? = nil, history: [String] = []) {
    self.step = step; self.scenario = scenario; self.meta = meta; self.tree = tree; self.screenshot = screenshot; self.history = history
  }
}

/// L1/L4: decide what one step means on the current screen.
public protocol StepDecider: Sendable {
  var name: String { get }
  func decide(_ ctx: StepContext) async throws -> (StepIntent, ModelUsage)
}

/// L2: find where to act on a screenshot. Returns a DEVICE point.
public protocol VisionGrounder: Sendable {
  var name: String { get }
  func ground(instruction: String, screenshot: Screenshot, screenSize: Point) async throws -> (Point?, ModelUsage)
  /// Asked when the element under the point does not seem to fit the step: is the target on this screen at all?
  /// `usage` is what `ground` returned with the point. Nil: this model's answer to `ground` can be taken as it is.
  func confirms(_ usage: ModelUsage, instruction: String, screenshot: Screenshot) async throws -> (Bool, ModelUsage)?
}
public extension VisionGrounder {
  func confirms(_ usage: ModelUsage, instruction: String, screenshot: Screenshot) async throws -> (Bool, ModelUsage)? { nil }
}

public struct Verdict: Codable, Sendable {
  public var passed: Bool
  public var confidence: Double?
  public var reason: String
  public init(passed: Bool, confidence: Double? = nil, reason: String) { self.passed = passed; self.confidence = confidence; self.reason = reason }
}

/// L3: judge an assertion the deterministic checker could not settle.
public protocol AssertionJudge: Sendable {
  var name: String { get }
  func judge(_ assertion: Assertion, tree: UITree, screenshot: Screenshot?) async throws -> (Verdict, ModelUsage)
}

// MARK: - Results (the one internal result model every report projects from)

public enum Status: String, Codable, Sendable { case passed, failed, skipped, error }

public enum DeviationKind: String, Codable, Sendable {
  case none
  case assertionFailed      // the app did not do what the playbook expects -> real failure, never healed
  case elementNotFound      // could not resolve the target on screen
  case unexpectedScreen     // an interrupt / different screen appeared
  case actionFailed         // injection failed
  case appStopped           // the app under test is no longer running: it crashed or was closed -> real failure, never healed
  case appNotInFront        // the app runs, but something else is on screen
  case timeout
  case infrastructure       // device / model / permissions problem, not the app
}

/// A pop-up nobody asked for that the engine closed before it went on with the step.
public struct Interruption: Codable, Hashable, Sendable {
  public var title: String
  public var text: String
  public var action: String      // "dismiss" or "accept"
  public var button: String      // what was tapped
  public var rule: String        // what allowed it: a front-matter entry or the built-in list
  public var screenshotPath: String?  // the pop-up just before it was closed; relative to the run directory
  public init(title: String, text: String, action: String, button: String, rule: String, screenshotPath: String? = nil) {
    self.title = title; self.text = text; self.action = action; self.button = button; self.rule = rule
    self.screenshotPath = screenshotPath
  }
}

public struct StepResult: Codable, Sendable {
  public var index: Int
  public var keyword: String
  public var text: String
  public var line: Int
  public var status: Status
  public var lane: Lane?
  public var resolvedBy: String?          // human-readable: "memory", "heuristic: id=button-LOGIN", "mlx tree: @e7"
  public var actions: [PlannedAction]
  public var outcomes: [ActionOutcome]
  public var models: [ModelUsage]
  public var deviation: DeviationKind
  public var message: String?
  public var durationMs: Double
  public var settleMs: Double?
  public var screenshotPath: String?      // relative to the run directory
  public var treePath: String?
  public var interruptions: [Interruption]?   // pop-ups handled during this step; its deviation is then unexpectedScreen, also when it passed
  public var change: ChangeClassification?    // What kind of app change explains a deviation (nil = none classified)
  public var pendingReview: Bool?             // Passed only via a fallback that changed stored memory; a proposal awaits review. Never set on assertion steps
  public var toolCalls: [ToolCallRecord]?     // Tool calls made by this step (backend checks), redacted
  public var crashReportPath: String?         // Relative to the run directory; with deviation appStopped, when the system wrote one
  public init(index: Int, keyword: String, text: String, line: Int, status: Status, lane: Lane? = nil, resolvedBy: String? = nil,
              actions: [PlannedAction] = [], outcomes: [ActionOutcome] = [], models: [ModelUsage] = [],
              deviation: DeviationKind = .none, message: String? = nil, durationMs: Double = 0, settleMs: Double? = nil,
              screenshotPath: String? = nil, treePath: String? = nil, interruptions: [Interruption]? = nil) {
    self.index = index; self.keyword = keyword; self.text = text; self.line = line; self.status = status; self.lane = lane
    self.resolvedBy = resolvedBy; self.actions = actions; self.outcomes = outcomes; self.models = models; self.deviation = deviation
    self.message = message; self.durationMs = durationMs; self.settleMs = settleMs; self.screenshotPath = screenshotPath; self.treePath = treePath
    self.interruptions = interruptions
  }
}

public struct ScenarioResult: Codable, Sendable {
  public var name: String
  public var tags: [String]
  public var status: Status
  public var steps: [StepResult]
  public var durationMs: Double
  public init(name: String, tags: [String], status: Status, steps: [StepResult], durationMs: Double) {
    self.name = name; self.tags = tags; self.status = status; self.steps = steps; self.durationMs = durationMs
  }
}

public struct RunResult: Codable, Sendable {
  public var runId: String
  public var tool: String                 // product name + version, from brand config
  public var playbookPath: String
  public var playbookId: String
  public var featureName: String
  public var device: DeviceInfo
  public var modelPolicy: String          // e.g. "local", "frontier", "offline-only"
  public var startedAt: Date
  public var durationMs: Double
  public var status: Status
  public var scenarios: [ScenarioResult]
  public var modelCalls: Int              // total model invocations (heuristic/memory excluded)
  public var memoryHits: Int
  public var environment: [String: String]
  public var warnings: [String]?          // why a pass may mean less than it seems, e.g. an unfinished import draft
  public var proposals: [Proposal]?       // Changes this run suggests; stored for review, never applied silently
  public var plan: RunPlan?               // How the run's `requires` were satisfied, shown before the first step
  public var teardownCalls: [ToolCallRecord]?  // Teardown tool calls, run whatever the outcome
  public var setupCalls: [ToolCallRecord]?     // Front-matter `setup` tool calls, run after the plan
  public var blocked: BlockedReason?      // Set when the run could not start or finish for reasons outside the app (status is then .skipped)
  public var egress: [String: Int]?       // "attempted", "blocked", "allowed" egress attempts under an org policy; nil without one
  public init(runId: String, tool: String, playbookPath: String, playbookId: String, featureName: String, device: DeviceInfo,
              modelPolicy: String, startedAt: Date, durationMs: Double, status: Status, scenarios: [ScenarioResult],
              modelCalls: Int, memoryHits: Int, environment: [String: String] = [:], warnings: [String]? = nil) {
    self.runId = runId; self.tool = tool; self.playbookPath = playbookPath; self.playbookId = playbookId; self.featureName = featureName
    self.device = device; self.modelPolicy = modelPolicy; self.startedAt = startedAt; self.durationMs = durationMs; self.status = status
    self.scenarios = scenarios; self.modelCalls = modelCalls; self.memoryHits = memoryHits; self.environment = environment
    self.warnings = warnings
  }
}

// MARK: - App changes, proposals, App Map

/// Why a step that used to work no longer matches. Only `regression` is a product bug; the others are test upkeep.
public enum ChangeKind: String, Codable, Sendable, CaseIterable {
  case renamed               // same control, new label or id
  case moved                 // same control, different position or container
  case insertedStep          // the app now needs an extra screen or tap before the target
  case removedStep           // a screen the playbook expects is skipped now
  case branch                // a different but valid variant (A/B test, feature flag)
  case preconditionMissing   // e.g. a login screen appeared: another playbook must run first
  case regression            // the app no longer does what the playbook expects: a failure, never healed
  case unknown
}

public struct ChangeClassification: Codable, Sendable {
  public var kind: ChangeKind
  public var confidence: Double?
  public var reason: String
  public var classifier: String            // "rule: <name>" or a model name
  public init(kind: ChangeKind, confidence: Double? = nil, reason: String, classifier: String) {
    self.kind = kind; self.confidence = confidence; self.reason = reason; self.classifier = classifier
  }
}

public enum ReviewState: String, Codable, Sendable { case pending, accepted, rejected }

/// A suggested change to memory, a playbook or the App Map. Stored in <project>/.understudy/proposals; a human accepts or rejects it.
public struct Proposal: Codable, Sendable, Identifiable {
  public var id: String
  public var createdAt: Date
  public var runId: String
  public var playbookPath: String
  public var playbookId: String
  public var scenario: String
  public var stepIndex: Int
  public var stepText: String
  public var kind: ChangeKind
  public var summary: String               // one sentence a reviewer reads first
  public var before: String?               // what memory or the playbook said
  public var after: String?                // what the engine saw or did instead
  public var memoryKey: String?            // decision-memory entry it would replace, if any
  public var playbookEdit: String?         // suggested text edit (inserted step, `requires` edge), if any
  public var evidence: [String]            // screenshot or tree paths, relative to the run directory
  public var state: ReviewState
  public var reviewedAt: Date?
  public var author: String?               // recorded identity of whoever caused the change; set only when a roles file exists
  public var approvals: [ReviewApproval]?  // reviewers who approved so far; set only under roles or two-person rules
  public init(id: String, createdAt: Date, runId: String, playbookPath: String, playbookId: String, scenario: String,
              stepIndex: Int, stepText: String, kind: ChangeKind, summary: String, before: String? = nil, after: String? = nil,
              memoryKey: String? = nil, playbookEdit: String? = nil, evidence: [String] = [], state: ReviewState = .pending,
              reviewedAt: Date? = nil) {
    self.id = id; self.createdAt = createdAt; self.runId = runId; self.playbookPath = playbookPath; self.playbookId = playbookId
    self.scenario = scenario; self.stepIndex = stepIndex; self.stepText = stepText; self.kind = kind; self.summary = summary
    self.before = before; self.after = after; self.memoryKey = memoryKey; self.playbookEdit = playbookEdit; self.evidence = evidence
    self.state = state; self.reviewedAt = reviewedAt
  }
}

/// One reviewer's approval of a proposal or of explored cases. `identity` is recorded, not authenticated.
public struct ReviewApproval: Codable, Hashable, Sendable {
  public var identity: String
  public var at: Date
  public init(identity: String, at: Date) { self.identity = identity; self.at = at }
}

/// One screen of the app as the engine has seen it. Stored in <project>/.understudy/appmap/<appId>-<platform>.json.
public struct AppMapScreen: Codable, Sendable, Hashable, Identifiable {
  public var id: String                    // stable signature of the screen's structure (not its changing values)
  public var name: String                  // best human name: navigation title, else most prominent text
  public var landmarks: [String]           // stable labels/ids that identify it
  public var visits: Int
  public var lastSeen: Date
  public var screenshotPath: String?       // absolute path or relative to the project
  public init(id: String, name: String, landmarks: [String], visits: Int = 1, lastSeen: Date, screenshotPath: String? = nil) {
    self.id = id; self.name = name; self.landmarks = landmarks; self.visits = visits; self.lastSeen = lastSeen; self.screenshotPath = screenshotPath
  }
}

public struct AppMapEdge: Codable, Sendable, Hashable {
  public var from: String                  // screen id
  public var to: String                    // screen id
  public var action: PlannedAction         // what moved the app from one to the other
  public var label: String                 // human-readable, e.g. "tap Login"
  public var count: Int
  public var lastSeen: Date
  public init(from: String, to: String, action: PlannedAction, label: String, count: Int = 1, lastSeen: Date) {
    self.from = from; self.to = to; self.action = action; self.label = label; self.count = count; self.lastSeen = lastSeen
  }
}

public struct AppMap: Codable, Sendable {
  public var version: Int
  public var appId: String
  public var platform: Platform
  public var screens: [AppMapScreen]
  public var edges: [AppMapEdge]
  public init(version: Int = 1, appId: String, platform: Platform, screens: [AppMapScreen] = [], edges: [AppMapEdge] = []) {
    self.version = version; self.appId = appId; self.platform = platform; self.screens = screens; self.edges = edges
  }
}

// MARK: - Tools, secrets, prerequisites

/// Where a catalogue tool comes from. All are normalised to MCP-style schemas.
public enum ToolSourceKind: String, Codable, Sendable, CaseIterable { case script, openapi, mcp, skill }

/// One tool in the run-time catalogue. `name` is qualified: "<source>.<tool>", e.g. "shop-api.add_to_cart".
public struct ToolSpec: Codable, Hashable, Sendable {
  public var name: String
  public var source: String
  public var kind: ToolSourceKind
  public var description: String
  public var inputSchemaJSON: String?     // JSON Schema text, as the source declares it
  public var outputSchemaJSON: String?
  public var readOnly: Bool               // policy: tools are treated as mutating unless declared read-only
  public var destructive: Bool
  public init(name: String, source: String, kind: ToolSourceKind, description: String, inputSchemaJSON: String? = nil,
              outputSchemaJSON: String? = nil, readOnly: Bool = false, destructive: Bool = false) {
    self.name = name; self.source = source; self.kind = kind; self.description = description
    self.inputSchemaJSON = inputSchemaJSON; self.outputSchemaJSON = outputSchemaJSON; self.readOnly = readOnly; self.destructive = destructive
  }
}

/// A tool call written in front-matter (`setup`, `teardown`). Argument values may hold `{{data.x}}`, `{{captured.x}}`, `<example>`.
public struct ToolInvocation: Codable, Hashable, Sendable {
  public var tool: String                 // qualified name, e.g. "shop-api.cancel_order"
  public var args: [String: String]
  public var when: String?                // run only if this value is set, e.g. "captured.order_id"
  public init(tool: String, args: [String: String] = [:], when: String? = nil) { self.tool = tool; self.args = args; self.when = when }
}

/// A typed check from front-matter `assertions:`, referenced by a step as `[id]`. Either a tool check or a judge check.
public struct TypedAssertion: Codable, Hashable, Sendable {
  public var tool: String?
  public var args: [String: String]
  public var expect: [String: String]     // JSONPath-like key ("$.status") -> expected value (JSON literal text)
  public var retryEverySeconds: Double?
  public var retryForSeconds: Double?
  public var judge: String?               // a natural-language claim for the L3 judge instead of a tool
  public var advisory: Bool               // advisory checks never fail CI alone
  public init(tool: String? = nil, args: [String: String] = [:], expect: [String: String] = [:], retryEverySeconds: Double? = nil,
              retryForSeconds: Double? = nil, judge: String? = nil, advisory: Bool = false) {
    self.tool = tool; self.args = args; self.expect = expect; self.retryEverySeconds = retryEverySeconds
    self.retryForSeconds = retryForSeconds; self.judge = judge; self.advisory = advisory
  }
}

/// Why a tool was called.
public enum ToolCallPurpose: String, Codable, Sendable { case probe, prerequisite, check, teardown, manual }

/// Evidence for one tool call. Arguments and results are stored with secrets replaced by their reference names.
public struct ToolCallRecord: Codable, Sendable {
  public var id: String
  public var tool: String
  public var purpose: ToolCallPurpose
  public var argumentsJSON: String        // redacted
  public var resultJSON: String?          // redacted
  public var ok: Bool
  public var error: String?
  public var policy: String?              // e.g. "allowed: read-only", "allowed: mutating in staging", "denied: *.delete_account"
  public var attempts: Int
  public var startedAt: Date
  public var durationMs: Double
  public var traceparent: String?         // The W3C traceparent sent to the tool ("00-<trace>-<step span>-01"); the OTel report joins it
  public init(id: String, tool: String, purpose: ToolCallPurpose, argumentsJSON: String, resultJSON: String? = nil, ok: Bool,
              error: String? = nil, policy: String? = nil, attempts: Int = 1, startedAt: Date, durationMs: Double,
              traceparent: String? = nil) {
    self.id = id; self.tool = tool; self.purpose = purpose; self.argumentsJSON = argumentsJSON; self.resultJSON = resultJSON
    self.ok = ok; self.error = error; self.policy = policy; self.attempts = attempts; self.startedAt = startedAt; self.durationMs = durationMs
    self.traceparent = traceparent
  }
}

/// A `requires` / `provides` / `invalidates` entry, e.g. `user.logged_in(role=retail)`, `cart.items == 1`, `screen == Settings`.
public struct Predicate: Codable, Hashable, Sendable {
  public var raw: String                  // as written in front-matter
  public var name: String                 // "user.logged_in", "cart.items", "screen"
  public var args: [String: String]       // "role": "retail"
  public var op: String?                  // "==", "!=", ">=", ... nil for a bare predicate
  public var value: String?
  public init(raw: String, name: String, args: [String: String] = [:], op: String? = nil, value: String? = nil) {
    self.raw = raw; self.name = name; self.args = args; self.op = op; self.value = value
  }
}

/// How the planner settled one predicate, in the fixed order it tries them.
public enum PrerequisiteStrategy: String, Codable, Sendable {
  case cached        // already true in this device session
  case probe         // a read-only tool or a screen check showed it true
  case tool          // a tool fast path made it true (API seed, deep link, state snapshot)
  case playbook      // a provider playbook whose `provides` matches ran first
  case appMap        // navigated there with an App Map route
  case unmet         // nothing could satisfy it: the run is blocked
}

public struct PlanItem: Codable, Sendable {
  public var predicate: Predicate
  public var strategy: PrerequisiteStrategy
  public var detail: String               // human-readable: "shop-api.add_to_cart(sku=…)", "playbook fixture.login", "route: Products → Settings"
  public var satisfied: Bool?             // nil until executed
  public var durationMs: Double?
  public var toolCalls: [ToolCallRecord]?
  public var error: String?
  public init(predicate: Predicate, strategy: PrerequisiteStrategy, detail: String, satisfied: Bool? = nil, durationMs: Double? = nil,
              toolCalls: [ToolCallRecord]? = nil, error: String? = nil) {
    self.predicate = predicate; self.strategy = strategy; self.detail = detail; self.satisfied = satisfied
    self.durationMs = durationMs; self.toolCalls = toolCalls; self.error = error
  }
}

public struct RunPlan: Codable, Sendable {
  public var items: [PlanItem]
  public init(items: [PlanItem]) { self.items = items }
}

/// A run that is neither passed nor failed: the environment or a prerequisite stopped it. `RunResult.status` is `.skipped`;
/// `run --ci` exits 4. Dependents of a failed provider playbook are blocked, not failed.
public struct BlockedReason: Codable, Sendable {
  public enum Kind: String, Codable, Sendable { case prerequisite, environment, policy }
  public var kind: Kind
  public var message: String
  public var predicate: String?
  public var tool: String?
  public init(kind: Kind, message: String, predicate: String? = nil, tool: String? = nil) {
    self.kind = kind; self.message = message; self.predicate = predicate; self.tool = tool
  }
}

// MARK: - Discovery, safety rails, team

/// Answers to the 17-question discovery questionnaire. Stored in `<project>/.suite/discovery.yaml`; every field optional
/// so a half-filled file is valid. The numbers refer to the plan's questionnaire table.
public struct DiscoveryAnswers: Codable, Hashable, Sendable {
  public struct Account: Codable, Hashable, Sendable {
    public var role: String
    public var secret: String?               // a `secret://` reference, never a value
    public var username: String?             // the login name or email typed with `secret` (plain or a `secret://` reference)
    public init(role: String, secret: String? = nil, username: String? = nil) { self.role = role; self.secret = secret; self.username = username }
  }
  public var appSummary: String?           // 1
  public var criticalJourneys: [Journey]?  // 2, most important first
  public var builds: [String]?             // 3
  public var environments: [String]?       // 3
  public var productionAllowed: Bool?      // 3; nil or false means never
  public var accounts: [Account]?          // 4
  public var otp: String?                  // 5
  public var dataTools: [String]?          // 6: OpenAPI paths, MCP servers, scripts
  public var backendChecks: [String]?      // 7
  public var featureFlags: [String]?       // 8
  public var locales: [String]?            // 9
  public var deepLinks: [String]?          // 10
  public var expectedPopups: [String]?     // 11
  public var forbidden: [String]?          // 12: plain-language deny-list, compiled into `ForbiddenRule`s
  public var outOfScope: [String]?         // 13: screen or feature names an exploring agent must not tap
  public var uiStack: String?              // 14
  public var devices: [String]?            // 15
  public var modelPolicy: String?          // 16: offline, local, frontier, auto
  public var approval: String?             // 17
  /// Permission prompts that may be allowed while exploring; everything else is declined. Empty or absent: all are declined.
  public var allowedPermissions: [String]?
  public init() {}
}

/// A journey from question 2: a plain name, or `{ name: …, ends: … }` where `ends` is the text (or texts) that must be on the
/// final screen, and must not have been visible before the last action, for the journey to count as completed.
public struct Journey: Codable, Hashable, Sendable, ExpressibleByStringLiteral {
  public var name: String
  public var ends: [String]?
  public init(name: String, ends: [String]? = nil) { self.name = name; self.ends = ends }
  public init(stringLiteral value: String) { self.init(name: value) }
  private enum Keys: String, CodingKey { case name, ends }
  public init(from decoder: Decoder) throws {
    if let s = try? decoder.singleValueContainer().decode(String.self) { self.init(name: s); return }
    let c = try decoder.container(keyedBy: Keys.self)
    let ends: [String]?
    if let list = try? c.decode([String].self, forKey: .ends) { ends = list } else {
      ends = try c.decodeIfPresent(String.self, forKey: .ends).map { [$0] }
    }
    self.init(name: try c.decode(String.self, forKey: .name), ends: ends?.filter { !$0.isEmpty })
  }
  public func encode(to encoder: Encoder) throws {
    guard let ends, !ends.isEmpty else { var c = encoder.singleValueContainer(); try c.encode(name); return }
    var c = encoder.container(keyedBy: Keys.self)
    try c.encode(name, forKey: .name); try c.encode(ends, forKey: .ends)
  }
}

/// One deny-list rule, matched by the engine against an action's target label, identifier and role before it is injected,
/// and against tool names and annotations. `pattern` is a case-insensitive glob or plain phrase.
public struct ForbiddenRule: Codable, Hashable, Sendable {
  public enum Effect: String, Codable, Sendable { case deny, confirm }
  public var pattern: String
  public var roles: [String]?              // nil matches every role
  public var effect: Effect
  public var reason: String
  public var source: String?               // e.g. "questionnaire 12", "builtin", "policy"
  public init(pattern: String, roles: [String]? = nil, effect: Effect = .deny, reason: String, source: String? = nil) {
    self.pattern = pattern; self.roles = roles; self.effect = effect; self.reason = reason; self.source = source
  }
}

public enum GuardDecision: String, Codable, Sendable { case allowed, denied, confirmed, declined }

/// One action the guard looked at. Every attempt is recorded, so a report can count attempted, blocked and executed.
public struct GuardRecord: Codable, Sendable {
  public var at: Date
  public var action: DeviceAction?
  public var tool: String?
  public var targetLabel: String?
  public var targetRole: String?
  public var decision: GuardDecision
  public var rule: String?                 // the matching rule's pattern
  public var reason: String?
  public init(at: Date, action: DeviceAction? = nil, tool: String? = nil, targetLabel: String? = nil, targetRole: String? = nil,
              decision: GuardDecision, rule: String? = nil, reason: String? = nil) {
    self.at = at; self.action = action; self.tool = tool; self.targetLabel = targetLabel; self.targetRole = targetRole
    self.decision = decision; self.rule = rule; self.reason = reason
  }
}

/// Checks every UI action before it reaches the device. The engine wraps each driver with it, so exploration, authored
/// steps, replay and prerequisite playbooks all pass through the same check.
public protocol ActionGuard: Sendable {
  func check(_ action: DeviceAction, target: UIElement?) -> (decision: GuardDecision, rule: ForbiddenRule?)
}

// MARK: - Errors / clock

public struct UnderstudyError: Error, CustomStringConvertible, Sendable {
  public var code: String
  public var message: String
  public init(_ code: String, _ message: String) { self.code = code; self.message = message }
  /// A driver's word for: the app under test stopped by itself.
  public static let appStopped = "app.stopped"
  public var description: String { "[\(code)] \(message)" }
}

public enum Clock {
  public static func nowMs() -> Double { Date().timeIntervalSince1970 * 1000 }
  public static func monoMs() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }
}
