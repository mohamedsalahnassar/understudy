// Offline check of the installed default models against config/models.lock.json.
// It detects change since the lock was written. It does not prove the weights are the publisher's.
import CryptoKit
import Engine
import Foundation
import UnderstudyCore

struct ModelLock: Decodable {
  struct File: Decodable { var path: String, bytes: Int, sha256: String }
  struct Model: Decodable { var id: String, repository: String, revision: String, source: String, location: String, files: [File] }
  var schema: String
  var models: [Model]

  enum Problem: Equatable {
    case folderMissing(String), missing(String), size(String), changed(String), unlisted(String)
    var text: String {
      switch self {
      case let .folderMissing(p): return "folder not found: \(p)"
      case let .missing(f): return "\(f) is missing"
      case let .size(f): return "\(f) has a different size"
      case let .changed(f): return "\(f) differs from the lock (hash)"
      case let .unlisted(f): return "\(f) is not in the lock"
      }
    }
  }

  /// `<PREFIX>MODELS_LOCK`, else config/ above the project, the working folder or the installed program.
  static func locate(project: URL) -> URL? {
    if let p = EngineEnv.value("MODELS_LOCK") { return absolute(p) }
    var out: [URL] = []
    let program = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath().deletingLastPathComponent()
    for start in [project, URL(fileURLWithPath: FileManager.default.currentDirectoryPath), program] {
      var dir = start.standardizedFileURL
      while dir.path != "/" { out.append(dir.appendingPathComponent("config/models.lock.json")); dir = dir.deletingLastPathComponent() }
    }
    return out.first { FileManager.default.fileExists(atPath: $0.path) }
  }

  static func load(_ url: URL) throws -> ModelLock {
    let lock = try JSONDecoder().decode(ModelLock.self, from: Data(contentsOf: url))
    guard lock.schema.hasPrefix("models-lock/") else { throw UnderstudyError("model-lock", "\(url.path) is not a model lock") }
    return lock
  }

  /// Where the lock's `location` is on this Mac: `hub:` is the Hugging Face cache, `support:` the support folder.
  static func folder(for model: Model) -> URL {
    let env = ProcessInfo.processInfo.environment
    let home = FileManager.default.homeDirectoryForCurrentUser
    if model.location.hasPrefix("hub:") {
      let hub = env["HF_HUB_CACHE"].map { URL(fileURLWithPath: $0) }
        ?? env["HF_HOME"].map { URL(fileURLWithPath: $0).appendingPathComponent("hub") }
        ?? home.appendingPathComponent(".cache/huggingface/hub")
      return hub.appendingPathComponent(String(model.location.dropFirst(4)))
    }
    let support = home.appendingPathComponent("Library/Application Support").appendingPathComponent(Brand.supportDirName)
    return support.appendingPathComponent(String(model.location.dropFirst("support:".count)))
  }

  /// Without `hash`, only presence and size are checked (instant). With it every file is read and hashed (a few seconds).
  static func check(_ model: Model, hash: Bool, in dir: URL? = nil) -> [Problem] {
    let dir = dir ?? folder(for: model)
    let fm = FileManager.default
    guard fm.fileExists(atPath: dir.path) else { return [.folderMissing(dir.path)] }
    var problems: [Problem] = []
    for f in model.files {
      let url = dir.appendingPathComponent(f.path)
      guard fm.fileExists(atPath: url.path) else { problems.append(.missing(f.path)); continue }
      let size = (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
      if size != f.bytes { problems.append(.size(f.path)); continue }
      if hash, sha256(of: url) != f.sha256 { problems.append(.changed(f.path)) }
    }
    let listed = Set(model.files.map(\.path))
    if let walk = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey]) {
      for case let u as URL in walk {
        let rel = String(u.path.dropFirst(dir.path.count + 1))
        if rel.hasPrefix(".cache") || u.lastPathComponent == ".DS_Store" { continue }
        if (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
        if !listed.contains(rel) { problems.append(.unlisted(rel)) }
      }
    }
    return problems
  }

  static func sha256(of url: URL) -> String? {
    guard let h = try? FileHandle(forReadingFrom: url.resolvingSymlinksInPath()) else { return nil }
    defer { try? h.close() }
    var hasher = SHA256()
    while let chunk = try? h.read(upToCount: 1 << 22), !chunk.isEmpty { hasher.update(data: chunk) }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }
}
