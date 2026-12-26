// Whether a test's last checks say anything: judged by code from the screens it went through, whoever wrote the test.
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import UnderstudyCore

public enum CheckStrength {
  private static func quoted(_ s: String) -> [String] { s.components(separatedBy: "\"").enumerated().filter { $0.offset % 2 == 1 }.map(\.element) }
  /// Whole words, case ignored, as `I should see` reads them.
  static func says(_ text: String, _ part: String) -> Bool {
    let p = ScreenText.spaces(part).trimmingCharacters(in: .whitespaces)
    guard !p.isEmpty else { return true }
    let edge = { (c: Character?) in c.map { $0.isLetter || $0.isNumber } == true }
    return ScreenText.spaces(text).range(of: (edge(p.first) ? "(?<![\\p{L}\\p{N}])" : "") + NSRegularExpression.escapedPattern(for: p) + (edge(p.last) ? "(?![\\p{L}\\p{N}])" : ""),
                                         options: [.regularExpression, .caseInsensitive]) != nil
  }
  private static func has(_ text: String, _ t: UITree) -> Bool {
    ScreenNames.shown(t).contains { says($0, text) } || t.elements.contains { $0.identifier == text }
  }

  /// `steps`: each step with the screen after it. Empty when at least one check after the last action is strong.
  static func doubts(_ steps: [(text: String, tree: UITree)], clean: UITree?, now: Date = Date()) -> [String] {
    let dated = steps.filter { s in quoted(s.text).contains { ScreenNames.unsteady($0, now: now) } }.map { "\"\($0.text)\" names a date or time, so it only works around now; a card or row can be named by its title alone, the part before the first comma" }
    guard let last = steps.lastIndex(where: { !LiveSession.isCheck($0.text) }) else { return ["nothing is done before the check"] + dated }
    let checks = steps[(last + 1)...]
    guard !checks.isEmpty else { return ["there is no check after the last action"] + dated }
    let before = last > 0 ? steps[last - 1].tree : clean
    let earlier = steps[..<last].map(\.tree)
    var why: [String] = [], strong = false, hides = false
    for c in checks {
      let q = quoted(c.text), negative = c.text.range(of: "should not|shouldn't|do not see|don't see", options: [.regularExpression, .caseInsensitive]) != nil
      guard let x = q.first else { why.append("\"\(c.text)\": only a screen's name is checked"); continue }
      if negative {
        if earlier.contains(where: { has(x, $0) }) { strong = true; hides = true } else { why.append("\"\(c.text)\": it was never on a screen before, so it can't have gone") }
      } else if q.count > 1 {
        let held = before.map { b in b.elements.contains { e in (e.label == x || e.identifier == x) && says(e.value ?? "", q[1]) } } ?? false
        if held { why.append("\"\(c.text)\": the field held that before the last action") } else { strong = true }
      } else if let before, has(x, before) {
        why.append("\"\(c.text)\": it was already on the screen before the last action")
      } else if let clean, has(x, clean), !steps[last].text.lowercased().contains("open the app") {
        why.append("\"\(c.text)\": a freshly started app shows it too")
      } else { strong = true }
    }
    let searches = steps[...last].contains { s in
      let q = quoted(s.text)
      return q.count == 2 && s.text.range(of: "^I (enter|type|fill)", options: [.regularExpression, .caseInsensitive]) != nil && q.contains { $0.lowercased().contains("search") }
    }
    if searches, !hides { return ["a search is only proved when something it should hide is gone: add I should not see \"…\" for an item that was listed before"] + dated }
    return (strong ? [] : why) + dated
  }
}

enum SmallPicture {
  static func jpeg(_ png: Data, width: Int) -> Data? {
    guard let source = CGImageSourceCreateWithData(png as CFData, nil), let full = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    let w = min(width, full.width), h = full.height * w / full.width
    guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    c.interpolationQuality = .high
    c.draw(full, in: CGRect(x: 0, y: 0, width: w, height: h))
    let out = NSMutableData()
    guard let image = c.makeImage(), let d = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(d, image, [kCGImageDestinationLossyCompressionQuality: 0.7] as CFDictionary)
    return CGImageDestinationFinalize(d) ? out as Data : nil
  }
}
