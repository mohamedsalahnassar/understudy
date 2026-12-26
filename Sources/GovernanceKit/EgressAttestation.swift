// `<run dir>/egress-attestation.json`: what a run tried to reach, from the engine's own log, plus an independent
// check by the operating system when the run was sandboxed (`scripts/zero-egress.sh` writes `<run dir>/sandbox.json`).
// Not signed here: the run manifest covers it.
import Foundation
import UnderstudyCore

/// What `scripts/zero-egress.sh` measured outside the engine. Every field optional: the script fills what it could.
public struct SandboxEvidence: Codable, Sendable {
  public var tool: String?                 // "sandbox-exec" or "lsof"
  public var profile: String?              // path of the profile used
  public var profileSHA256: String?
  public var command: String?
  public var exitCode: Int?
  public var engineInsideSandbox: Bool?    // the engine pid descends from the sandboxed process
  public var processChain: [String]?       // "pid ppid command" lines from the engine up to the sandboxed process
  public var deniedOutbound: Int?          // network denies the kernel logged for the engine's process tree during the run
  public var deniedSample: [String]?
  public var negativeControlDenied: Bool?  // a planted outbound attempt inside the same sandbox was denied and logged
  public var lsofSamples: Int?
  public var lsofNonLoopback: [String]?
  public var note: String?
}

public struct EgressAttestation: Codable, Sendable {
  public struct OrgPolicySummary: Codable, Sendable {
    public var organisation: String
    public var hash: String
    public var modelPolicy: String
    public var egressAllow: [String]
    public var approvedProviders: [String]
    public init(organisation: String, hash: String, modelPolicy: String, egressAllow: [String], approvedProviders: [String]) {
      self.organisation = organisation; self.hash = hash; self.modelPolicy = modelPolicy; self.egressAllow = egressAllow; self.approvedProviders = approvedProviders
    }
  }
  public struct Destination: Codable, Sendable {
    public var channel: String
    public var destination: String
    public var decision: String
    public var count: Int
  }
  public var kind = "egress-attestation"
  public var version = 1
  public var runId: String
  public var createdAt: Date
  public var engine: String
  public var modelPolicy: String
  public var modelCalls: Int
  public var orgPolicy: OrgPolicySummary?
  public var orgPolicyHashInRun: String?   // the hash the engine recorded in result.json when the run started
  public var egress: [String: Int]         // recomputed from egress.jsonl
  public var egressInResult: [String: Int]?
  public var destinations: [Destination]
  public var sandbox: SandboxEvidence?
  public var notes: [String]

  public init(runId: String, createdAt: Date, engine: String, modelPolicy: String, modelCalls: Int, orgPolicy: OrgPolicySummary?,
              orgPolicyHashInRun: String?, records: [EgressRecord], egressInResult: [String: Int]?, sandbox: SandboxEvidence?) {
    self.runId = runId; self.createdAt = createdAt; self.engine = engine; self.modelPolicy = modelPolicy; self.modelCalls = modelCalls
    self.orgPolicy = orgPolicy; self.orgPolicyHashInRun = orgPolicyHashInRun; self.egressInResult = egressInResult; self.sandbox = sandbox
    egress = EgressLog.counts(records)
    var tally: [String: Destination] = [:]
    for r in records {
      let k = "\(r.channel.rawValue)|\(r.destination)|\(r.decision.rawValue)"
      tally[k, default: Destination(channel: r.channel.rawValue, destination: r.destination, decision: r.decision.rawValue, count: 0)].count += 1
    }
    destinations = tally.values.sorted { ($0.channel, $0.destination, $0.decision) < ($1.channel, $1.destination, $1.decision) }
    var n: [String] = ["Counts come from the engine's own log (egress.jsonl); they show what the engine asked for, not what the OS let through."]
    if orgPolicy == nil && orgPolicyHashInRun == nil { n.append("No org policy was in force: the engine kept no egress log, so the counts are empty by design.") }
    if sandbox == nil { n.append("No sandbox evidence: the run was not checked by the operating system.") }
    else { n.append("The sandbox section is an independent check: the kernel denied network access outside loopback for the sandboxed process tree.") }
    notes = n
  }
}

// MARK: - Writing it

public extension EgressAttestation {
  static let fileName = "egress-attestation.json"

  /// Built from the run folder's own files. `sandbox.json` is looked for in `sandboxFolders`, in order.
  static func build(for r: RunResult, runDir: URL, sandboxFolders: [URL]) -> EgressAttestation {
    let records = EgressLog.read(runDir.appendingPathComponent("egress.jsonl"))
    let sandboxFile = sandboxFolders.map { $0.appendingPathComponent("sandbox.json") }.first { FileManager.default.fileExists(atPath: $0.path) }
    let sandbox = sandboxFile.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(SandboxEvidence.self, from: $0) }
    let org = PolicyContext.lock.map {
      OrgPolicySummary(organisation: $0.policy.organisation, hash: $0.hash, modelPolicy: $0.policy.modelPolicy,
                       egressAllow: $0.policy.egressAllow, approvedProviders: $0.policy.approvedProviders)
    }
    return EgressAttestation(runId: r.runId, createdAt: Date(), engine: "\(Brand.productName) \(Brand.version)", modelPolicy: r.modelPolicy,
                             modelCalls: r.modelCalls, orgPolicy: org, orgPolicyHashInRun: r.environment["orgPolicyHash"],
                             records: records, egressInResult: r.egress, sandbox: sandbox)
  }

  @discardableResult
  func write(to folder: URL) throws -> URL {
    let out = folder.appendingPathComponent(Self.fileName)
    let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]; e.dateEncodingStrategy = .iso8601
    try e.encode(self).write(to: out, options: .atomic)
    return out
  }
}
