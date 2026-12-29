// `uiautomator dump` XML → normalised UITree, shaped like the iOS tree so one playbook can drive both platforms.
import Foundation
import UnderstudyCore

struct AndroidTree {
  var elements: [UIElement] = []
  /// Ref of the element holding input focus, and the raw dump facts the driver needs.
  var focusedRef: String?
  var screen = Point(x: 0, y: 0)
  let density: Double  // pixels per dp
  /// Companion trees only: where each element lives, so a node action can find it again.
  var targets: [String: Target] = [:]
  /// The apps whose windows are on screen.
  var packages: Set<String> = []

  /// A node as the companion addresses it: window and child indices ("0.2.1"), plus what it looked like, to refuse a stale one.
  struct Target: Equatable { var path: String; var bounds: [Int]; var cls: String }

  /// `screenPx` is the natural (unrotated) size in pixels.
  init(xml: String, density: Double, screenPx: Point) throws {
    self.density = density
    guard let from = xml.range(of: "<hierarchy"), let to = xml.range(of: "</hierarchy>", options: .backwards),
          let root = try XMLDocument(xmlString: String(xml[from.lowerBound..<to.upperBound])).rootElement() else {
      throw UnderstudyError("android.dump", "uiautomator returned no UI hierarchy")
    }
    let sideways = ["1", "3"].contains(root.attribute(forName: "rotation")?.stringValue ?? "0")
    screen = Point(x: (sideways ? screenPx.y : screenPx.x) / density, y: (sideways ? screenPx.x : screenPx.y) / density)
    packages = Set(Self.nodes(root).compactMap { $0.attribute(forName: "package")?.stringValue }.filter { !$0.isEmpty })
    for n in Self.nodes(root) { _ = visit(Node(n)) }
    dropCovered(from: 0)
    markTabs()
  }

  /// The companion's `tree` reply (see companion/android/README.md): windows topmost first, nodes with short keys.
  init(companion json: [String: Any], density: Double, screenPx: Point) throws {
    self.density = density
    guard let windows = json["windows"] as? [[String: Any]] else { throw UnderstudyError("android.companion", "the companion's tree has no windows") }
    let sideways = [1, 3].contains(json["rotation"] as? Int ?? 0)
    screen = Point(x: (sideways ? screenPx.y : screenPx.x) / density, y: (sideways ? screenPx.x : screenPx.y) / density)
    for w in windows {
      guard let root = w["root"] as? [String: Any], let index = w["w"] as? Int else { continue }
      let from = elements.count
      if let p = w["pkg"] as? String { packages.insert(p) }
      if let n = Node(json: root, path: String(index)) { _ = visit(n) }
      dropCovered(from: from)
    }
    markTabs()
  }

  private static func nodes(_ e: XMLElement) -> [XMLElement] { e.elements(forName: "node") }

  private struct Node {
    let cls: String, text: String, desc: String, id: String, hint: String
    let clickable, scrollable, checkable, checked, enabled, focused, selected, password: Bool
    let bounds: [Double], children: [Node]
    var target: Target?
    /// The companion sends no text while a field shows its hint, so what it does send is the field's own.
    var textIsContent = false
    init(_ e: XMLElement) {
      func s(_ k: String) -> String { (e.attribute(forName: k)?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
      func b(_ k: String) -> Bool { s(k) == "true" }
      cls = s("class").components(separatedBy: ".").last ?? ""; text = e.attribute(forName: "text")?.stringValue ?? ""; desc = s("content-desc"); hint = s("hint")
      id = s("resource-id")
      clickable = b("clickable") || b("long-clickable"); scrollable = b("scrollable"); checkable = b("checkable"); checked = b("checked")
      enabled = s("enabled") != "false"; focused = b("focused"); selected = b("selected"); password = b("password")
      bounds = s("bounds").split(whereSeparator: { !"-0123456789".contains($0) }).compactMap { Double($0) }
      children = AndroidTree.nodes(e).map(Node.init)
    }
    /// nil for a node that is not drawn. `text` of a password field is a mask: the companion never sends the real one.
    init?(json j: [String: Any], path: String) {
      if j["hid"] as? Bool == true || j["c"] == nil { return nil }
      func s(_ k: String) -> String { (j[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
      func b(_ k: String) -> Bool { j[k] as? Bool == true }
      cls = (j["c"] as? String ?? "").components(separatedBy: ".").last ?? ""; text = j["t"] as? String ?? ""; desc = s("d"); hint = s("h")
      id = s("r")
      clickable = b("clk"); scrollable = b("scr"); checkable = b("chk"); checked = b("chd")
      enabled = !b("dis"); focused = b("foc"); selected = b("sel"); password = b("pw")
      let box = (j["b"] as? [Int]) ?? []
      bounds = box.map(Double.init)
      children = ((j["k"] as? [Any]) ?? []).enumerated().compactMap { i, k in
        (k as? [String: Any]).flatMap { Node(json: $0, path: "\(path).\(i)") }
      }
      target = Target(path: path, bounds: box, cls: j["c"] as? String ?? "")
      textIsContent = true
    }
    /// Readable texts below this node, icon-font glyphs left out.
    var texts: [String] { children.flatMap { (AndroidTree.isGlyph($0.text) ? [] : [$0.text]) + $0.texts } }
    /// Spoken names below this node; test ids are not names.
    var spoken: [String] { children.flatMap { ($0.desc.isEmpty || AndroidTree.isIdentifier($0.desc) ? [] : [$0.desc]) + $0.spoken } }
    var hasInteractiveChild: Bool { children.contains { $0.clickable || $0.checkable || $0.cls == "EditText" || $0.hasInteractiveChild } }
  }

  /// Empty, or only private-use characters (icon fonts).
  private static func isGlyph(_ s: String) -> Bool { s.unicodeScalars.allSatisfy { $0.properties.generalCategory == .privateUse } }

  /// React Native puts `testID` in content-desc, where other apps put the spoken label. "button-LOGIN" is an id, "Add to cart" is not.
  static func isIdentifier(_ s: String) -> Bool {
    s.contains(where: { $0 == "-" || $0 == "_" }) && !s.contains(where: \.isWhitespace) && s.contains(where: \.isLetter)
  }

  private mutating func visit(_ n: Node) -> [String] {
    let role = Self.role(n)
    // "button-SIGN UP" around the text "SIGN UP" is a test id too, although it contains a space.
    let descIsId = Self.isIdentifier(n.desc) || ([n.text] + n.texts).contains { !$0.isEmpty && (n.desc.hasSuffix("-" + $0) || n.desc.hasSuffix("_" + $0)) }
    let resource = n.id.hasPrefix("android:id/") || n.id.hasSuffix(":id/action_bar_root") ? "" : n.id.components(separatedBy: ":id/").last ?? n.id
    let identifier = descIsId ? n.desc : resource
    let spoken = descIsId ? "" : n.desc
    let texts = n.clickable && !n.hasInteractiveChild ? n.texts : []
    let isField = role == "textField" || role == "secureTextField"

    var label = isField ? (n.hint.isEmpty ? spoken : n.hint) : (spoken.isEmpty ? n.text : spoken)
    if label.isEmpty, !isField, (1...6).contains(texts.count) { label = texts.joined(separator: ", ") }
    // An icon button in Compose keeps its spoken name on the icon inside it.
    if label.isEmpty, identifier.isEmpty, texts.isEmpty, n.clickable, !n.hasInteractiveChild, n.spoken.count == 1 { label = n.spoken[0] }
    var value = isField && (n.textIsContent || n.text != n.hint) ? n.text : ""
    if role == "switch" { value = n.checked ? "1" : "0" }
    else if n.checkable, n.checked { value = "selected" }

    // Layout containers say nothing: their children move up to the nearest element that does.
    let meaningful = !label.isEmpty || !identifier.isEmpty || isField || role == "switch" || n.clickable
    guard meaningful, n.bounds.count == 4, n.bounds[2] > n.bounds[0], n.bounds[3] > n.bounds[1] else { return n.children.flatMap { visit($0) } }

    func dp(_ px: Double) -> Double { (px / density * 10).rounded() / 10 }
    let ref = "e\(elements.count + 1)", index = elements.count
    elements.append(UIElement(ref: ref, role: role, label: label.isEmpty ? nil : label, identifier: identifier.isEmpty ? nil : identifier,
                              value: value.isEmpty ? nil : value,
                              frame: Rect(x: dp(n.bounds[0]), y: dp(n.bounds[1]), width: dp(n.bounds[2] - n.bounds[0]), height: dp(n.bounds[3] - n.bounds[1])),
                              enabled: n.enabled))
    if let t = n.target { targets[ref] = t }
    if n.focused { focusedRef = ref }
    if n.selected, n.clickable { selected.insert(ref) }
    // A button and the single text drawn on it are one thing; keeping both would make every lookup ambiguous.
    if role == "button" || role == "switch", !n.hasInteractiveChild, n.texts.count <= 1 { return [ref] }
    elements[index].children = n.children.flatMap { visit($0) }
    return [ref]
  }
  private var selected: Set<String> = []

  private static func role(_ n: Node) -> String {
    switch n.cls {
    case "EditText", "AutoCompleteTextView", "MultiAutoCompleteTextView": return n.password ? "secureTextField" : "textField"
    case "Switch", "SwitchCompat", "CheckBox", "ToggleButton": return "switch"
    case "Button", "ImageButton", "Spinner", "RadioButton", "CheckedTextView": return "button"
    default: break
    }
    if n.clickable { return "button" }
    switch n.cls {
    case "TextView": return "text"
    case "ImageView", "Image": return "image"
    default: return "other"
    }
  }

  /// A selection bar lies over the toolbar and both hold a "More options": what is drawn later is on top, so of two
  /// buttons with the same name in the same place, neither inside the other, the earlier one can't be reached.
  private mutating func dropCovered(from start: Int) {
    func inside(_ i: Int, _ ref: String) -> Bool {
      elements[i].children.contains { c in c == ref || elements[start...].firstIndex { $0.ref == c }.map { inside($0, ref) } == true }
    }
    let named = elements.indices.filter { $0 >= start && elements[$0].role == "button" && !(elements[$0].label ?? "").isEmpty }
    let gone = Set(named.filter { i in named.contains { j in
      guard j > i, elements[i].label == elements[j].label else { return false }
      let a = elements[i].frame, b = elements[j].frame
      let w = min(a.x + a.width, b.x + b.width) - max(a.x, b.x), h = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
      return w > 0 && h > 0 && w * h >= 0.6 * min(a.width * a.height, b.width * b.height) && !inside(i, elements[j].ref)
    } }.map { elements[$0].ref })
    guard !gone.isEmpty else { return }
    elements.removeAll { gone.contains($0.ref) }
    for i in elements.indices { elements[i].children.removeAll { gone.contains($0) } }
    for ref in gone { targets[ref] = nil }
  }

  /// Same rule as iOS: three or more equal-height buttons in one row in the bottom fifth, exactly one selected.
  private mutating func markTabs() {
    let low = elements.indices.filter { elements[$0].role == "button" && elements[$0].frame.midY > screen.y * 0.8 }
    for (_, row) in Dictionary(grouping: low, by: { Int(elements[$0].frame.y.rounded()) })
    where row.count >= 3 && row.filter({ selected.contains(elements[$0].ref) }).count == 1 {
      for i in row { elements[i].role = "tab"; if selected.contains(elements[i].ref) { elements[i].value = "selected" } }
    }
  }
}
