// What leaves the Mac: trees and texts with secret values replaced, and screenshots with the frame of every field or
// element that holds one painted over. A picture that needs painting and cannot be edited is not sent.
import CoreGraphics
import Foundation
import ImageIO
import UnderstudyCore
import UniformTypeIdentifiers

struct ScreenMask: Sendable {
  /// Resolved secret values: passwords, and user names given as `secret://`.
  let secrets: [String]
  init(secrets: [String]) { self.secrets = secrets.filter { !$0.isEmpty }.sorted { $0.count > $1.count } }

  func text(_ s: String) -> String {
    // A secret shown with other spaces than it was written with is still the secret.
    let plain = ScreenText.spaces(s)
    let masked = secrets.reduce(plain) { out, secret in
      let secret = ScreenText.spaces(secret)
      var out = out.replacingOccurrences(of: secret, with: TemplateData.mask, options: .caseInsensitive)
      // As it reads inside JSON.
      if let d = try? JSONEncoder().encode(secret) {
        let escaped = String(String(decoding: d, as: UTF8.self).dropFirst().dropLast())
        if escaped != secret { out = out.replacingOccurrences(of: escaped, with: TemplateData.mask) }
      }
      return out
    }
    return masked == plain ? s : masked
  }
  func holds(_ s: String?) -> Bool { s.map { text($0) != $0 } ?? false }

  /// The elements whose pixels must not be sent. `typed` are fields a secret was typed into.
  func covered(_ tree: UITree, typed: Set<ElementKey> = []) -> [Rect] {
    tree.elements.filter { e in
      let secure = e.role == "secureTextField" && !(e.value ?? "").isEmpty
      let filled = InputFields.fieldRoles.contains(e.role) && typed.contains { $0.role == e.role && ($0.identifier != nil ? $0.identifier == e.identifier : $0.label == e.label) }
      return secure || filled || holds(e.label) || holds(e.value) || holds(e.identifier)
    }.map(\.frame)
  }

  /// The PNG to send, or nil when it cannot be made safe.
  func picture(_ shot: Screenshot, tree: UITree, typed: Set<ElementKey> = []) -> Data? {
    let rects = covered(tree, typed: typed)
    if rects.isEmpty { return shot.png }
    guard shot.scale > 0, let source = CGImageSourceCreateWithData(shot.png as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    for r in rects {
      // Device points from the top left to pixels from the bottom left, a little wider than the frame.
      let box = CGRect(x: r.x * shot.scale, y: Double(image.height) - (r.y + r.height) * shot.scale,
                       width: r.width * shot.scale, height: r.height * shot.scale).insetBy(dx: -4, dy: -4)
      context.fill(box)
    }
    let out = NSMutableData()
    guard let painted = context.makeImage(),
          let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, painted, nil)
    return CGImageDestinationFinalize(destination) ? out as Data : nil
  }
}
