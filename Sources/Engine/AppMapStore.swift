// The App Map: screens the engine has seen and the actions that moved between them.
// Stored in <project>/<work dir>/appmap/<appId>-<platform>.json.
import CryptoKit
import Foundation
import UnderstudyCore

/// What identifies a screen: its structure, never what the user typed, times, counts or list contents.
struct ScreenFacts {
  var id: String
  var name: String
  var landmarks: [String]

  init(_ tree: UITree) {
    let tabs = tree.elements.filter { $0.role == "tab" }
    let selected = tabs.first { $0.value == "selected" }?.label
    let inputRoles: Set<String> = ["textField", "secureTextField", "switch"]
    // A screen root the app named itself, plus the fields it has. Both survive scrolling, typing and loading.
    let anchors = Set(tree.elements.compactMap { e -> String? in
      guard let i = e.identifier, !i.isEmpty else { return nil }
      let isRoot = i.hasSuffix("-screen") || i.hasSuffix("_screen") || i.hasSuffix("Screen")
      return isRoot || inputRoles.contains(e.role) ? Self.generic(i) : nil
    }).sorted()

    let texts = tree.elements.filter { $0.role == "text" }.compactMap { Self.staticText($0.label) }
    let buttons = tree.elements.filter { $0.role == "button" || $0.role == "link" }.compactMap { Self.staticText($0.label) }
    let title = texts.first

    var key: [String]
    if !anchors.isEmpty {
      key = ["anchors"] + anchors
    } else if let selected {
      // A tab's own screen. Its texts can be web content or a list, so only the first one counts, and only near the top level.
      key = ["tab", selected, title ?? ""]
    } else if let title {
      key = ["title", title] + (tabs.isEmpty ? Set(buttons).sorted() : [])
    } else {
      let ids = Set(tree.elements.compactMap { $0.identifier }.map(Self.generic)).sorted()
      key = ["plain"] + ids + Set(buttons).sorted()
    }
    let joined = ([tree.platform.rawValue] + key).map { "\($0.utf8.count):\($0)" }.joined()
    id = SHA256.hash(data: Data(joined.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    name = title ?? selected ?? buttons.first ?? "Untitled screen"
    var seen = Set<String>()
    landmarks = Array((anchors + [selected.map { "tab \($0)" }, title].compactMap { $0 } + buttons + texts)
      .filter { seen.insert($0).inserted }.prefix(12))
  }

  /// "row-17" and "row-18" are the same kind of thing.
  private static func generic(_ identifier: String) -> String {
    identifier.replacingOccurrences(of: "[0-9]+", with: "#", options: .regularExpression)
  }

  /// A label worth remembering: not an icon glyph, nothing with digits (times, counts, amounts), no loading placeholder.
  private static func staticText(_ label: String?) -> String? {
    guard let t = label?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, t.count <= 80,
          !t.unicodeScalars.contains(where: { (0xE000...0xF8FF).contains($0.value) || $0.value >= 0xF0000 }),
          !t.contains(where: \.isNumber), !t.lowercased().hasPrefix("loading") else { return nil }
    return t
  }
}

public final class AppMapStore: @unchecked Sendable {
  public let url: URL
  private let root: URL
  private let lock = NSLock()
  private var map: AppMap
  private var start: AppMap   // as it was read, so that saving adds to what other runs saved since
  private var last: String?   // screen the previous observation was on

  public static func url(root: URL, appId: String, platform: Platform) -> URL {
    root.appendingPathComponent("appmap").appendingPathComponent("\(safeFileName(appId))-\(platform.rawValue).json")
  }

  /// `root` is <project>/<work dir>. A missing or unreadable file is an empty map.
  public init(root: URL, appId: String, platform: Platform) {
    self.root = root
    url = Self.url(root: root, appId: appId, platform: platform)
    let stored = (try? Data(contentsOf: url)).flatMap { try? EngineJSON.decoder().decode(AppMap.self, from: $0) }
    map = stored ?? AppMap(appId: appId, platform: platform)
    start = map
  }

  /// Every map stored under `root`, one per app and platform.
  public static func maps(root: URL) -> [AppMap] {
    let files = (try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("appmap"), includingPropertiesForKeys: nil)) ?? []
    return files.filter { $0.pathExtension == "json" }
      .compactMap { (try? Data(contentsOf: $0)).flatMap { try? EngineJSON.decoder().decode(AppMap.self, from: $0) } }
      .sorted { ($0.appId, $0.platform.rawValue) < ($1.appId, $1.platform.rawValue) }
  }

  /// The map as it is now.
  public var snapshot: AppMap { lock.withLock { map } }

  public func screenId(for tree: UITree) -> String { ScreenFacts(tree).id }

  /// Forget the current screen, so the next observation starts a new path (between scenarios).
  public func startTrail() { lock.withLock { last = nil } }

  /// Call after the actions of a step (or with no actions for a first look). `label` describes the move;
  /// pass step text with placeholders, not values.
  public func observe(tree: UITree, screenshotPath: String?, after actions: [PlannedAction], label: String) {
    let facts = ScreenFacts(tree), now = Date()
    lock.withLock {
      let shot = screenshotPath.flatMap { keep($0, screen: facts.id) }
      if let i = map.screens.firstIndex(where: { $0.id == facts.id }) {
        map.screens[i].visits += 1
        map.screens[i].lastSeen = now
        if let shot { map.screens[i].screenshotPath = shot }
      } else {
        var name = facts.name, n = 2
        while map.screens.contains(where: { $0.name == name }) { name = "\(facts.name) (\(n))"; n += 1 }
        map.screens.append(AppMapScreen(id: facts.id, name: name, landmarks: facts.landmarks, lastSeen: now, screenshotPath: shot))
      }
      defer { last = facts.id }
      // A relaunch is not a way from one screen to another.
      guard let from = last, from != facts.id, let action = actions.last, !actions.contains(where: { $0.kind == .launch }) else { return }
      // Refs mean nothing in another snapshot, and typed text can be a password.
      var stored = action
      stored.ref = nil; stored.text = nil
      var words = label
      for t in actions.compactMap(\.text) where t.count > 2 { words = words.replacingOccurrences(of: t, with: "…") }
      if let i = map.edges.firstIndex(where: { $0.from == from && $0.to == facts.id && $0.action == stored }) {
        map.edges[i].count += 1
        map.edges[i].lastSeen = now
        map.edges[i].label = words
      } else {
        map.edges.append(AppMapEdge(from: from, to: facts.id, action: stored, label: words, lastSeen: now))
      }
    }
  }

  /// Shortest way by number of moves; empty when already there, nil when the map knows no way.
  public func route(from: String, to: String) -> [AppMapEdge]? { snapshot.route(from: from, to: to) }

  /// A screen by id, name or landmark.
  public func screen(named name: String) -> AppMapScreen? { snapshot.screen(named: name) }

  public func save() throws {
    try lock.withLock {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      // Several devices can be testing the same app.
      let fd = open(url.path + ".lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
      if fd >= 0 { flock(fd, LOCK_EX) }
      defer { if fd >= 0 { close(fd) } }
      if let now = (try? Data(contentsOf: url)).flatMap({ try? EngineJSON.decoder().decode(AppMap.self, from: $0) }) { map = Self.merge(map, since: start, into: now) }
      try EngineJSON.encoder(pretty: true).encode(map).write(to: url, options: .atomic)
      start = map
    }
  }

  /// `now` is what the file holds, `mine` grew out of `start`.
  static func merge(_ mine: AppMap, since start: AppMap, into now: AppMap) -> AppMap {
    var out = now
    for s in mine.screens {
      let before = start.screens.first { $0.id == s.id }?.visits ?? 0
      if let i = out.screens.firstIndex(where: { $0.id == s.id }) {
        out.screens[i].visits += s.visits - before
        if s.lastSeen > out.screens[i].lastSeen { out.screens[i].lastSeen = s.lastSeen; out.screens[i].screenshotPath = s.screenshotPath ?? out.screens[i].screenshotPath }
      } else {
        var new = s, n = 2
        while out.screens.contains(where: { $0.name == new.name }) { new.name = "\(s.name) (\(n))"; n += 1 }
        out.screens.append(new)
      }
    }
    for e in mine.edges {
      func same(_ x: AppMapEdge) -> Bool { x.from == e.from && x.to == e.to && x.action == e.action }
      let before = start.edges.first(where: same)?.count ?? 0
      if let i = out.edges.firstIndex(where: same) {
        out.edges[i].count += e.count - before
        if e.lastSeen > out.edges[i].lastSeen { out.edges[i].lastSeen = e.lastSeen; out.edges[i].label = e.label }
      } else { out.edges.append(e) }
    }
    return out
  }

  /// Copies the screenshot next to the map (run folders get deleted). Returns the path relative to the project.
  private func keep(_ path: String, screen: String) -> String? {
    let fm = FileManager.default, source = URL(fileURLWithPath: path)
    guard let data = try? Data(contentsOf: source) else { return nil }
    let folder = "screens/" + url.deletingPathExtension().lastPathComponent
    let file = url.deletingLastPathComponent().appendingPathComponent(folder).appendingPathComponent("\(screen).png")
    try? fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard (try? data.write(to: file, options: .atomic)) != nil else { return nil }
    return "\(root.lastPathComponent)/appmap/\(folder)/\(screen).png"
  }
}

extension AppMap {
  public func route(from: String, to: String) -> [AppMapEdge]? {
    let known = Set(screens.map(\.id))
    guard known.contains(from), known.contains(to) else { return nil }
    if from == to { return [] }
    var paths: [String: [AppMapEdge]] = [from: []], queue = [from], next = 0
    let ordered = edges.sorted { $0.count > $1.count }   // among equally short ways, the well-trodden one
    while next < queue.count {
      let at = queue[next]; next += 1
      for e in ordered where e.from == at && paths[e.to] == nil {
        paths[e.to] = paths[at]! + [e]
        if e.to == to { return paths[e.to] }
        queue.append(e.to)
      }
    }
    return nil
  }

  /// Exact id or name first, then a landmark, then part of a name; the most visited wins a tie.
  public func screen(named query: String) -> AppMapScreen? {
    let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !q.isEmpty else { return nil }
    let byUse = screens.sorted { $0.visits > $1.visits }
    return byUse.first { $0.id == q || $0.name.lowercased() == q }
      ?? byUse.first { $0.landmarks.contains { $0.lowercased() == q } }
      ?? byUse.first { $0.name.lowercased().contains(q) }
  }
}
