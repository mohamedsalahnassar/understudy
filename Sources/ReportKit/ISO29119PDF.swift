// A small flowing-text PDF writer on CoreGraphics and CoreText only. Text is drawn as text, so it can be selected and searched.
import CoreGraphics
import CoreText
import Foundation
import ImageIO

enum PDFBlock {
  case title(String)
  case subtitle(String)
  case heading(Int, String)                         // 1 or 2
  case paragraph(String)
  case mono(String)
  case bullets([String])
  case keyValues([(String, String)])
  case table(header: [String], widths: [CGFloat], rows: [[String]])   // widths are fractions of the text width
  case image(CGImage, caption: String)
  case spacer(CGFloat)
  case pageBreak
}

struct PDFLayout {
  static let page = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)   // A4
  static let margin: CGFloat = 54
  static let top: CGFloat = 72
  static let bottom: CGFloat = 64
}

enum ISO29119PDF {
  /// Renders `blocks` to PDF data. `header` is the small text at the top of every page; the footer carries `footer` and the page number.
  static func render(_ blocks: [PDFBlock], title: String, header: String, footer: String) -> Data {
    // Two passes: the first only counts pages, so that "page n of N" is right.
    let first = draw(blocks, title: title, header: header, footer: footer, total: 0)
    return draw(blocks, title: title, header: header, footer: footer, total: first.pages).data
  }

  // MARK: fonts

  private static func font(_ name: String, _ size: CGFloat) -> CTFont { CTFontCreateWithName(name as CFString, size, nil) }
  private static let body = font("Helvetica", 9.5)
  private static let bold = font("Helvetica-Bold", 9.5)
  private static let mono = font("Menlo", 8)

  private static func attributed(_ s: String, font: CTFont, color: CGColor = CGColor(gray: 0.1, alpha: 1)) -> NSAttributedString {
    return NSAttributedString(string: s, attributes: [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
      NSAttributedString.Key(kCTLigatureAttributeName as String): 0,        // keeps "fi" and "fl" as two letters in extracted text
    ])
  }

  // MARK: drawing

  private final class Canvas {
    let ctx: CGContext
    let data: NSMutableData
    var y: CGFloat = PDFLayout.page.height - PDFLayout.top
    var pages = 0
    let header: String, footer: String, total: Int

    init(title: String, header: String, footer: String, total: Int) {
      data = NSMutableData()
      var box = PDFLayout.page
      let consumer = CGDataConsumer(data: data as CFMutableData)!
      let info: [CFString: Any] = [kCGPDFContextTitle: title, kCGPDFContextCreator: "Understudy", kCGPDFContextSubject: footer]
      ctx = CGContext(consumer: consumer, mediaBox: &box, info as CFDictionary)!
      self.header = header; self.footer = footer; self.total = total
    }

    var textWidth: CGFloat { PDFLayout.page.width - 2 * PDFLayout.margin }
    var floor: CGFloat { PDFLayout.bottom }

    func newPage() {
      if pages > 0 { finishPage() }
      ctx.beginPDFPage(nil)
      pages += 1
      y = PDFLayout.page.height - PDFLayout.top
    }

    func finishPage() {
      line(header, at: PDFLayout.page.height - 40, font: ISO29119PDF.font("Helvetica", 7.5), gray: 0.4)
      ctx.setStrokeColor(CGColor(gray: 0.75, alpha: 1)); ctx.setLineWidth(0.5)
      ctx.move(to: CGPoint(x: PDFLayout.margin, y: PDFLayout.bottom - 10)); ctx.addLine(to: CGPoint(x: PDFLayout.page.width - PDFLayout.margin, y: PDFLayout.bottom - 10)); ctx.strokePath()
      line(footer, at: PDFLayout.bottom - 24, font: ISO29119PDF.font("Helvetica", 7), gray: 0.35)
      let n = total > 0 ? "Page \(pages) of \(total)" : "Page \(pages)"
      line(n, at: PDFLayout.bottom - 36, font: ISO29119PDF.font("Helvetica", 7), gray: 0.35)
      ctx.endPDFPage()
    }

    func line(_ s: String, at baseline: CGFloat, font: CTFont, gray: CGFloat) {
      let l = CTLineCreateWithAttributedString(ISO29119PDF.attributed(s, font: font, color: CGColor(gray: gray, alpha: 1)))
      ctx.textPosition = CGPoint(x: PDFLayout.margin, y: baseline)
      CTLineDraw(l, ctx)
    }

    func close() -> Data {
      if pages == 0 { newPage() }
      finishPage()
      ctx.closePDF()
      return data as Data
    }

    /// Height `s` needs in `width`.
    func height(_ s: NSAttributedString, width: CGFloat) -> CGFloat {
      let fs = CTFramesetterCreateWithAttributedString(s)
      return ceil(CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRange(), nil, CGSize(width: width, height: .greatestFiniteMagnitude), nil).height)
    }

    /// Draws text at the cursor, continuing on new pages when it does not fit.
    func text(_ s: NSAttributedString, x: CGFloat = PDFLayout.margin, width: CGFloat? = nil, after: CGFloat = 4) {
      let w = width ?? textWidth
      guard s.length > 0 else { return }
      let fs = CTFramesetterCreateWithAttributedString(s)
      var location = 0
      while location < s.length {
        if pages == 0 || y - 14 < floor { newPage() }
        let avail = y - floor
        let rect = CGRect(x: x, y: floor, width: w, height: avail)
        let frame = CTFramesetterCreateFrame(fs, CFRange(location: location, length: 0), CGPath(rect: rect, transform: nil), nil)
        let visible = CTFrameGetVisibleStringRange(frame)
        if visible.length == 0 { newPage(); continue }
        CTFrameDraw(frame, ctx)
        let lines = CTFrameGetLines(frame) as! [CTLine]
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(), &origins)
        var descent: CGFloat = 0
        if let last = lines.last { CTLineGetTypographicBounds(last, nil, &descent, nil) }
        let used = y - (rect.minY + (origins.last?.y ?? 0) - descent)
        location += visible.length
        y -= used
        if location < s.length { newPage() }
      }
      y -= after
    }
  }

  private static func draw(_ blocks: [PDFBlock], title: String, header: String, footer: String, total: Int) -> (data: Data, pages: Int) {
    let c = Canvas(title: title, header: header, footer: footer, total: total)
    c.newPage()
    for b in blocks {
      switch b {
      case .title(let s): c.text(attributed(s, font: font("Helvetica-Bold", 22)), after: 6)
      case .subtitle(let s): c.text(attributed(s, font: font("Helvetica", 12), color: CGColor(gray: 0.35, alpha: 1)), after: 10)
      case .heading(let level, let s):
        if c.y - 60 < c.floor { c.newPage() }
        c.y -= level == 1 ? 10 : 6
        c.text(attributed(s, font: font("Helvetica-Bold", level == 1 ? 14 : 11)), after: 4)
      case .paragraph(let s): c.text(attributed(s, font: body), after: 6)
      case .mono(let s): c.text(attributed(s, font: mono, color: CGColor(gray: 0.2, alpha: 1)), x: PDFLayout.margin + 8, width: c.textWidth - 8, after: 6)
      case .bullets(let items):
        for i in items { c.text(attributed("\u{2022} " + i, font: body), x: PDFLayout.margin + 8, width: c.textWidth - 8, after: 2) }
        c.y -= 4
      case .keyValues(let rows):
        for (k, v) in rows { row([k, v], widths: [0.28, 0.72], bold: [true, false], c) }
        c.y -= 6
      case .table(let header, let widths, let rows):
        row(header, widths: widths, bold: header.map { _ in true }, c, shade: true)
        for r in rows { row(r, widths: widths, bold: r.map { _ in false }, c) }
        c.y -= 6
      case .image(let img, let caption):
        let maxW: CGFloat = 200, maxH: CGFloat = 300
        let scale = min(maxW / CGFloat(img.width), maxH / CGFloat(img.height), 1)
        let w = CGFloat(img.width) * scale, h = CGFloat(img.height) * scale
        if c.y - h - 20 < c.floor { c.newPage() }
        c.ctx.draw(img, in: CGRect(x: PDFLayout.margin, y: c.y - h, width: w, height: h))
        c.y -= h + 4
        c.text(attributed(caption, font: font("Helvetica", 8), color: CGColor(gray: 0.35, alpha: 1)), after: 8)
      case .spacer(let h): c.y -= h
      case .pageBreak: c.newPage()
      }
    }
    return (c.close(), c.pages)
  }

  /// One table row: cells side by side, the row as tall as its tallest cell; kept on one page unless it is taller than one.
  private static func row(_ cells: [String], widths: [CGFloat], bold boldFlags: [Bool], _ c: Canvas, shade: Bool = false) {
    let pad: CGFloat = 4
    let xs = widths.reduce(into: [CGFloat(0)]) { $0.append($0.last! + $1) }
    let attrs = zip(cells, boldFlags).map { attributed(String($0.prefix(700)), font: $1 ? bold : body) }
    let cellWidths = widths.map { $0 * c.textWidth - 2 * pad }
    let h = zip(attrs, cellWidths).map { c.height($0, width: $1) }.max()! + 2 * pad
    if c.pages == 0 || c.y - h < c.floor { c.newPage() }
    let top = c.y
    if shade {
      c.ctx.setFillColor(CGColor(gray: 0.93, alpha: 1))
      c.ctx.fill(CGRect(x: PDFLayout.margin, y: top - h, width: c.textWidth, height: h))
    }
    for (i, a) in attrs.enumerated() {
      c.y = top - pad
      c.text(a, x: PDFLayout.margin + xs[i] * c.textWidth + pad, width: cellWidths[i], after: 0)
    }
    c.ctx.setStrokeColor(CGColor(gray: 0.8, alpha: 1)); c.ctx.setLineWidth(0.4)
    c.ctx.move(to: CGPoint(x: PDFLayout.margin, y: top - h)); c.ctx.addLine(to: CGPoint(x: PDFLayout.margin + c.textWidth, y: top - h)); c.ctx.strokePath()
    c.y = top - h
  }

  /// A frame, scaled down to at most `maxPixels` on its long side and re-encoded as JPEG, so the PDF stays small.
  static func thumbnail(_ url: URL, maxPixels: Int = 360) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                                 kCGImageSourceCreateThumbnailWithTransform: true]
    guard let small = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
    // Through JPEG data, so the PDF embeds the compressed bytes instead of raw pixels.
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return small }
    CGImageDestinationAddImage(dest, small, [kCGImageDestinationLossyCompressionQuality: 0.6] as CFDictionary)
    guard CGImageDestinationFinalize(dest), let provider = CGDataProvider(data: data as CFData),
          let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return small }
    return jpeg
  }
}
