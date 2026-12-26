// On-device OCR (Apple Vision): the text on a screenshot with its boxes in device points. No model download, no network.
// For screens whose accessibility tree says little (web views, remote sheets, canvases) and as a cheap pre-check for
// text claims. OCR reads pixels only: it cannot tell a button from a heading, or a disabled control from an enabled one.
import Foundation
import ImageIO
import UnderstudyCore
import CoreText
import Vision

public struct OCRText: Codable, Hashable, Sendable {
  public var text: String
  public var frame: Rect        // device points, like UIElement.frame
  public var confidence: Double
  public init(text: String, frame: Rect, confidence: Double) {
    self.text = text; self.frame = frame; self.confidence = confidence
  }
}

public enum OCRAnchors {
  /// Recognised lines in reading order (top to bottom, then left to right).
  public static func recognize(_ screenshot: Screenshot, languages: [String] = ["en-US"], fast: Bool = false) throws -> [OCRText] {
    guard let source = CGImageSourceCreateWithData(screenshot.png as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
      throw UnderstudyError("ocr.image", "the screenshot is not a readable image")
    }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = fast ? .fast : .accurate
    request.usesLanguageCorrection = false      // UI text must come back as drawn, not as a dictionary would have it
    request.recognitionLanguages = languages
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    let scale = screenshot.scale > 0 ? screenshot.scale : 1
    let width = Double(image.width) / scale, height = Double(image.height) / scale
    let found = (request.results ?? []).compactMap { observation -> OCRText? in
      guard let best = observation.topCandidates(1).first else { return nil }
      let b = observation.boundingBox           // normalised, origin bottom left
      return OCRText(text: best.string,
                     frame: Rect(x: b.minX * width, y: (1 - b.maxY) * height, width: b.width * width, height: b.height * height),
                     confidence: Double(best.confidence))
    }
    return found.sorted { abs($0.frame.y - $1.frame.y) > 4 ? $0.frame.y < $1.frame.y : $0.frame.x < $1.frame.x }
  }

  /// The first use after an installation makes macOS compile the recogniser, up to a minute. Setup does it ahead of time.
  public static func warmUp() throws {
    let r = VNRecognizeTextRequest()
    r.recognitionLevel = .accurate
    r.usesLanguageCorrection = false
    r.recognitionLanguages = ["en-US"]
    guard let c = CGContext(data: nil, width: 400, height: 120, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
    c.setFillColor(CGColor(gray: 1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 400, height: 120))
    let text = NSAttributedString(string: "Ready", attributes: [.init(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 60, nil)])
    c.textPosition = CGPoint(x: 40, y: 40)
    CTLineDraw(CTLineCreateWithAttributedString(text), c)
    if let image = c.makeImage() { try VNImageRequestHandler(cgImage: image, options: [:]).perform([r]) }
  }

  /// Lines that show `query` as whole words, ignoring case, accents, curly quotes and runs of spaces.
  public static func find(_ query: String, in texts: [OCRText]) -> [OCRText] {
    texts.filter { holds($0.text, query) }
  }

  /// Like `find`, but also true when the phrase wraps over consecutive lines.
  public static func shows(_ query: String, in texts: [OCRText]) -> Bool {
    !find(query, in: texts).isEmpty || holds(texts.map(\.text).joined(separator: " "), query)
  }

  private static func normalise(_ s: String) -> String {
    let plain = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
      .replacingOccurrences(of: "’", with: "'").replacingOccurrences(of: "‘", with: "'")
      .replacingOccurrences(of: "“", with: "\"").replacingOccurrences(of: "”", with: "\"")
    return plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  private static func holds(_ text: String, _ query: String) -> Bool {
    let q = normalise(query)
    guard !q.isEmpty else { return false }
    let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: q) + "(?![\\p{L}\\p{N}])"
    return normalise(text).range(of: pattern, options: .regularExpression) != nil
  }
}
