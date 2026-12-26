import AppKit
import XCTest
import UnderstudyCore
@testable import ModelKit

final class OCRAnchorsTests: XCTestCase {
  /// Black text on white, drawn at 2 pixels per point.
  private func screenshot(_ lines: [(String, CGPoint)]) throws -> Screenshot {
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 600, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor.white.setFill(); NSRect(x: 0, y: 0, width: 800, height: 600).fill()
    for (text, at) in lines {   // `at` is in pixels from the top left
      text.draw(at: NSPoint(x: at.x, y: 600 - at.y - 48),
                withAttributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.black])
    }
    NSGraphicsContext.restoreGraphicsState()
    let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    return Screenshot(png: png, pixelWidth: 800, pixelHeight: 600, scale: 2, captureMs: 0)
  }

  func testRecognisesTextWithBoxesInPoints() throws {
    let texts = try OCRAnchors.recognize(screenshot([("Sign in", CGPoint(x: 100, y: 100)),
                                                     ("Forgot password", CGPoint(x: 100, y: 400))]))
    XCTAssertEqual(texts.map(\.text), ["Sign in", "Forgot password"])
    let first = try XCTUnwrap(texts.first).frame
    XCTAssertEqual(first.x, 50, accuracy: 8)
    XCTAssertTrue((45...80).contains(first.y + first.height / 2), "\(first)")
  }

  func testMatchingIsWholeWordAndIgnoresCaseAndQuotes() {
    let texts = [OCRText(text: "What’s New in", frame: Rect(x: 0, y: 0, width: 1, height: 1), confidence: 1),
                 OCRText(text: "Calendar settings", frame: Rect(x: 0, y: 2, width: 1, height: 1), confidence: 1)]
    XCTAssertTrue(OCRAnchors.shows("what's new", in: texts))
    XCTAssertTrue(OCRAnchors.shows("What's New in Calendar", in: texts), "wraps over two lines")
    XCTAssertEqual(OCRAnchors.find("calendar", in: texts).count, 1)
    XCTAssertFalse(OCRAnchors.shows("Calendar setting", in: texts))
    XCTAssertFalse(OCRAnchors.shows("", in: texts))
  }

  func testRejectsDataThatIsNotAnImage() {
    let bad = Screenshot(png: Data("nope".utf8), pixelWidth: 1, pixelHeight: 1, scale: 1, captureMs: 0)
    XCTAssertThrowsError(try OCRAnchors.recognize(bad))
  }
}
