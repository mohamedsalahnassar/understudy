import Foundation
import Testing
import UnderstudyCore
@testable import Engine

@Suite struct SpecialSpaceTests {
  private func el(_ role: String, _ label: String, ref: String = "e1", y: Double = 100) -> UIElement {
    UIElement(ref: ref, role: role, label: label, frame: Rect(x: 20, y: y, width: 300, height: 40))
  }
  private func tree(_ elements: [UIElement]) -> UITree {
    UITree(platform: .ios, screenSize: Point(x: 402, y: 874), elements: elements.enumerated().map { i, e in
      var e = e; e.ref = "e\(i + 1)"; e.frame.y = 100 + Double(i) * 60; return e
    }, capturedAtMs: 0, captureMs: 0)
  }

  @Test func masksSecretsWhateverSpacesEitherSideUses() {
    for (secret, shown) in [("open sesame", "open\u{00A0}sesame"), ("open\u{202F}sesame", "open sesame"), ("open sesame", "open sesame")] {
      let mask = ScreenMask(secrets: [secret])
      #expect(mask.holds("Code: \(shown)"))
      #expect(!mask.text("Code: \(shown)").contains("sesame"))
    }
    #expect(ScreenMask(secrets: ["zzz"]).text("AED\u{00A0}20") == "AED\u{00A0}20", "nothing else is rewritten")
  }

  @Test func aStepFindsAControlWrittenWithAPlainSpace() {
    let t = tree([el("button", "Overall, AED\u{00A0}20")])
    #expect(ElementResolver.find("Overall, AED 20", in: t, wantsText: false)?.ref == "e1")
    #expect(ElementResolver.find("aed 20", in: t, wantsText: false)?.ref == "e1")
    // The control written exactly as the step is wins over one that differs in the space.
    let two = tree([el("button", "AED\u{00A0}20"), el("button", "AED 20")])
    #expect(ElementResolver.find("AED 20", in: two, wantsText: false)?.ref == "e2")
  }
}
