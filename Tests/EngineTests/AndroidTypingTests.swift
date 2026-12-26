import Testing
import UnderstudyCore
@testable import DeviceKit

@Suite struct AndroidTypingTests {
  @Test func exactReadback() throws {
    let xml = #"<hierarchy><node class="android.widget.EditText" text=" a! " bounds="[0,0][100,50]"/></hierarchy>"#
    let tree = try AndroidTree(xml: xml, density: 1, screenPx: Point(x: 100, y: 100))
    #expect(tree.elements.first?.value == " a! ")
    let matches = AndroidADBDriver.matchesReadback
    #expect(matches("a!", "a!", false))
    #expect(!matches("a", "a!", false))
    #expect(!matches("a?", "a!", true))
    #expect(!matches("••", "a!", false))
    #expect(matches("••", "a!", true))
    #expect(!matches("•", "a!", true))
  }
}
