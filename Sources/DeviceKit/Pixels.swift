// Pictures of a screen: as PNG, and as a small fingerprint that says whether it still moves.
import CoreGraphics
import Foundation
import ImageIO
import UnderstudyCore

enum Pixels {
  static func png(_ img: CGImage) throws -> Data {
    let data = NSMutableData()
    guard let dst = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw UnderstudyError("capture.png", "no PNG encoder") }
    CGImageDestinationAddImage(dst, img, nil)
    guard CGImageDestinationFinalize(dst) else { throw UnderstudyError("capture.png", "PNG encoding failed") }
    return data as Data
  }

  /// 32×32 average luminance.
  static func fingerprint(_ img: CGImage) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32 * 32)
    out.withUnsafeMutableBytes { buf in
      guard let ctx = CGContext(data: buf.baseAddress, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 32,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
      ctx.interpolationQuality = .medium
      ctx.draw(img, in: CGRect(x: 0, y: 0, width: 32, height: 32))
    }
    return out
  }

  /// Moving content changes the mean or one cell a lot; a blinking text caret (measured cell change < 20) does neither.
  static func changed(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    var sum = 0, peak = 0
    for i in a.indices { let d = abs(Int(a[i]) - Int(b[i])); sum += d; peak = max(peak, d) }
    return Double(sum) / Double(a.count) > 0.4 || peak > 40
  }
}
