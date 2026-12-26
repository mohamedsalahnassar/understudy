// What belongs into the tree of an iOS screen, whichever way it was read.
import Foundation
import UnderstudyCore

enum TreeBuilder {
  /// What a person can see: no keyboard keys, nothing scrolled off the screen (iOS reports off-screen scroll content too,
  /// and "I should see X" must not pass on it).
  static func visible(_ all: [UIElement], screen: Point) -> [UIElement] {
    var kept = withoutKeyboard(all).filter { e in
      !e.children.isEmpty || (e.frame.x < screen.x && e.frame.y < screen.y && e.frame.x + e.frame.width > 0 && e.frame.y + e.frame.height > 0)
    }
    let refs = Set(kept.map(\.ref))
    for i in kept.indices where !kept[i].children.isEmpty { kept[i].children.removeAll { !refs.contains($0) } }
    return kept
  }

  /// Drops the on-screen keyboard (30+ keys): noise for deciders, and it would change the screen signature. Use pressKey("return") for its return key.
  static func withoutKeyboard(_ all: [UIElement]) -> [UIElement] {
    guard let space = all.first(where: { $0.identifier == "space" && $0.role == "button" }), all.contains(where: { $0.identifier == "delete" && $0.role == "button" }),
          let panel = all.last(where: { $0.role == "other" && $0.label == nil && $0.frame.x <= 0 && $0.frame.y < space.frame.y && $0.frame.y + $0.frame.height > space.frame.y + space.frame.height })
    else { return all }
    let top = panel.frame.y
    return all.filter { e in
      if e.frame.y >= top { return false }
      // empty suggestion slots in the bar right above the keys
      return !(e.role == "button" && e.label == nil && e.identifier == nil && e.frame.y >= top - 50)
    }
  }

  /// UIActivityIndicatorView while spinning: a small square without identifier whose value is "1" (its label is localised).
  static func isBusyIndicator(_ e: UIElement) -> Bool {
    e.role == "other" && e.identifier == nil && e.value == "1" && e.frame.width == e.frame.height && e.frame.width > 8 && e.frame.width <= 60
  }

  /// iOS tab-bar items arrive as plain AXButtons. A row of 3+ equal-height buttons in the bottom fifth with exactly one selected is a tab bar.
  static func markTabs(_ elements: inout [UIElement], _ selected: Set<String>, height: Double) {
    let candidates = elements.indices.filter { elements[$0].role == "button" && elements[$0].frame.midY > height * 0.8 }
    for (_, row) in Dictionary(grouping: candidates, by: { Int(elements[$0].frame.y.rounded()) }) where row.count >= 3 {
      guard row.filter({ selected.contains(elements[$0].ref) }).count == 1 else { continue }
      for i in row {
        elements[i].role = "tab"
        if selected.contains(elements[i].ref) { elements[i].value = "selected" }
      }
    }
  }
}
