import ArgumentParser
import DeviceKit
import Engine
import Foundation
import GovernanceKit
import UnderstudyCore

struct DoctorCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "doctor", abstract: "Check that this Mac is ready to run playbooks.",
                                                  discussion: "Exits 1 only if neither iOS nor Android is ready. Model checks only warn.")
  @OptionGroup var project: ProjectOptions
  @Flag(help: "Print one JSON object instead of text.") var json = false
  @Flag(help: "Read every model file and compare its SHA-256 with config/models.lock.json (a few seconds). A mismatch exits 1.") var verifyModels = false

  private struct Report: Encodable {
    struct Check: Encodable { var status: String, name: String, detail: String }
    var ready: Bool, platforms: [Check], checks: [Check]
  }

  enum Mark: String { case ok = "✓", warn = "!", bad = "✗" }

  /// What keeps each platform from running. One usable platform is enough: nobody needs a simulator to test an Android app.
  struct Readiness {
    var common: [String] = [], ios: [String] = [], android: [String] = []
    /// A phone or tablet is never picked by itself, so a run needs `--device`.
    var androidNeedsDevice = false

    func blockers(_ p: Platform) -> [String] { common + (p == .ios ? ios : android) }
    var usable: Bool { Platform.allKnown.contains { blockers($0).isEmpty } }
    func line(_ p: Platform) -> (Mark, String) {
      let b = blockers(p)
      guard b.isEmpty else { return (usable ? .warn : .bad, "not ready: " + b.joined(separator: "; ")) }
      return (.ok, p == .android && androidNeedsDevice ? "ready, but only with `--device <id>`: no emulator is running" : "ready")
    }
  }

  func run() async throws {
    var ready = Readiness()
    var checks: [Report.Check] = []
    func line(_ m: Mark, _ what: String, _ detail: String) {
      checks.append(.init(status: "\(m)", name: what, detail: detail))
      if !json { say("\(m.rawValue) \(what.padding(toLength: 18, withPad: " ", startingAt: 0)) \(detail)") }
    }
    func firstLine(_ s: String) -> String { s.split(separator: "\n").first.map(String.init) ?? "" }

    let xcode = Shell.run("/usr/bin/xcodebuild", ["-version"], timeout: 60)
    if xcode.status == 0 { line(.ok, "Xcode", xcode.stdout.split(separator: "\n").joined(separator: ", ")) }
    else {
      line(.warn, "Xcode", (xcode.timedOut ? "xcodebuild did not answer" : firstLine(xcode.stderr)) + "; needed for iOS")
      ready.ios.append("Xcode")
    }

    do {
      let booted = try await Factory.deviceProvider(for: .ios).listDevices().filter { $0.state == "booted" }
      if booted.isEmpty { line(.warn, "Simulator", "none booted"); ready.ios.append("no booted simulator") }
      for d in booted { line(.ok, "Simulator", "\(d.name), \(d.platform.rawValue) \(d.osVersion), \(d.id)") }
    } catch { line(.warn, "Simulator", "\(error)"); ready.ios.append("simulators can't be listed") }

    await android(line, &ready)

    do {
      switch await IOSSimulatorProvider.helperState() {
      case .ready: line(.ok, "iOS test helper", "built for this Xcode")
      case .notBuilt: line(.ok, "iOS test helper", "not built yet; the first run does it (about half a minute)")
      case .missing: line(.bad, "iOS test helper", "its sources are missing from this installation"); ready.ios.append("no test helper")
      }
    }

    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(Brand.supportDirName)
    let python = EngineEnv.value("PYTHON").map(absolute) ?? support.appendingPathComponent("venv/bin/python")
    if FileManager.default.isExecutableFile(atPath: python.path) {
      let v = Shell.run(python.path, ["--version"], timeout: 30)
      line(v.status == 0 ? .ok : .warn, "Model runtime", "\(python.path) (\(firstLine(v.stdout + v.stderr)))")
    } else { line(.warn, "Model runtime", "no Python environment at \(python.path); local models are unavailable") }

    switch PolicyContext.current {             // the org policy lock
    case .absent: line(.ok, "Org policy", "none: nothing is locked")
    case let .locked(l): line(.ok, "Org policy", "\(l.policy.organisation), models ≤ \(l.policy.modelPolicy), egress \(l.policy.egressAllow.joined(separator: ", ")) (\(l.source))")
    case let .invalid(source, reason): line(.bad, "Org policy", "invalid at \(source): \(reason)"); ready.common.append("the org policy is invalid")
    }
    if Roles.isActive(project: project.root) {
      line(.ok, "Roles", "\(Roles.fileURL(project: project.root).path); you are \(RoleIdentity.current(directory: project.root)) (\(RoleIdentity.label))")
    }

    // Versions before 0.1.0-beta.2 kept the first one in the Hugging Face cache, where it still works.
    let hub = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub/models--mlx-community--Qwen3-VL-2B-Instruct-4bit/snapshots")
    let models = support.appendingPathComponent("models")
    for (lane, places) in [("Tree model (L1)", [models.appendingPathComponent("Qwen3-VL-2B-Instruct-4bit"), hub]), ("Vision model (L2)", [models.appendingPathComponent("MAI-UI-2B-4bit")])] {
      let found = places.first { !((try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? []).isEmpty }
      line(found != nil ? .ok : .warn, lane, found?.path ?? "not installed; `\(Brand.cliName) setup --models` gets it")
    }
    let modelsOK = modelLock(project.root, line)
    let codex = Shell.run("codex", ["--version"], timeout: 30)
    line(codex.status == 0 ? .ok : .warn, "Codex CLI", codex.status == 0 ? firstLine(codex.stdout) : "not found; the frontier policy is unavailable")

    let found = checks.count
    if !json { say("") }
    for (p, name) in [(Platform.ios, "iOS"), (.android, "Android")] { let (m, text) = ready.line(p); line(m, name, text) }
    if json {
      let r = Report(ready: ready.usable, platforms: Array(checks[found...]), checks: Array(checks[..<found]))
      say(String(decoding: try EngineJSON.encoder().encode(r), as: UTF8.self))
    }
    if verifyModels && !modelsOK { throw ExitCode(1) }
    guard ready.usable else {
      if !json { say("\nNo platform is ready; `\(Brand.cliName) run` can't work yet.") }
      throw ExitCode(1)
    }
  }

  /// Checks the installed default models against the lock, offline. Returns false only for a mismatch found by `--verify-models`.
  private func modelLock(_ root: URL, _ line: (Mark, String, String) -> Void) -> Bool {
    guard let url = ModelLock.locate(project: root), let lock = try? ModelLock.load(url) else {
      line(.warn, "Model lock", "no config/models.lock.json found; the installed weights can't be checked")
      return !verifyModels
    }
    var ok = true
    for m in lock.models {
      let problems = ModelLock.check(m, hash: verifyModels)
      let what = "Model lock"
      if problems.isEmpty {
        line(.ok, what, verifyModels ? "\(m.id), \(m.repository)@\(m.revision.prefix(8)): \(m.files.count) files match the lock" : "\(m.id), \(m.repository)@\(m.revision.prefix(8)): files present with the locked sizes (run with --verify-models to hash them)")
      } else {
        line(verifyModels ? .bad : .warn, what, "\(m.id): " + problems.prefix(3).map(\.text).joined(separator: "; ") + (problems.count > 3 ? "; and \(problems.count - 3) more" : ""))
        ok = false
      }
    }
    return ok
  }

  private func android(_ line: (Mark, String, String) -> Void, _ ready: inout Readiness) async {
    guard let adb = Factory.adbPath else {
      ready.android.append("adb not found")
      return line(.warn, "Android", "adb not found; only needed to test Android apps (install the SDK or set ANDROID_HOME)")
    }
    line(.ok, "Android adb", adb)
    do {
      let devices = try await Factory.deviceProvider(for: .android).listDevices()
      let booted = devices.filter { $0.state == "booted" }, physical = devices.filter { $0.state == "connected" }
      for d in booted { line(.ok, "Android device", "\(d.name), android \(d.osVersion), \(d.id)") }
      for d in booted + physical {
        let state = await AndroidCompanion.status(adb: adb, serial: d.id)
        line(state.isReady ? .ok : .warn, "Android companion", "\(d.id): \(state)")
      }
      for d in physical { line(.ok, "Android device", "\(d.name), android \(d.osVersion), \(d.id): a real device, used only with `--device \(d.id)`") }
      for d in devices where !["booted", "connected", "shutdown"].contains(d.state) { line(.warn, "Android device", "\(d.id) is \(d.state)") }
      ready.androidNeedsDevice = booted.isEmpty
      guard booted.isEmpty, physical.isEmpty else { return }
      ready.android.append("no running emulator")
      let avds = devices.filter { $0.state == "shutdown" }.map(\.name)
      line(.warn, "Android device", avds.isEmpty ? "none connected and no emulator defined"
           : "none running; `run --platform android --device <name>` starts one of: \(avds.joined(separator: ", "))")
    } catch { line(.warn, "Android device", "\(error)"); ready.android.append("devices can't be listed") }
  }

}

private extension Platform { static let allKnown: [Platform] = [.ios, .android] }
