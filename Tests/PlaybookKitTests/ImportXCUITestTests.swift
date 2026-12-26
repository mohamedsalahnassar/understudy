import Foundation
import Testing
import UnderstudyCore
@testable import PlaybookKit

private let suite: [String: String] = [
  "UITests/ShopUITests.swift": #"""
    import XCTest

    final class ShopUITests: BaseCase {
        let product = "Tea \u{2013} green"

        func testLoginShowsHome() throws {
            let email = app.textFields["email"]
            email.tap()
            email.typeText("jo@example.com")
            app.secureTextFields["Password"].typeText("hunter22")
            app.buttons["Log in"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["Welcome"].waitForExistence(timeout: 5), "shows \(describe(app))")
            XCTAssertFalse(app.alerts.firstMatch.exists)
            XCTAssertEqual(app.staticTexts["total"].label, "12 EUR")
            app.swipeUp()
            app.tabBars.buttons["Basket"].tap()
        }

        func testRobots() {
            openBasket()
                .add(product, times: 2)
                .go(to: .checkout)
                .assertPage(.checkout)
        }

        func testGuardsAndWaits() {
            let cell = app.cells["first"]
            guard cell.waitForExistence(timeout: 2) else {
                XCTFail("no cell")
                return
            }
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.staticTexts["Loading"])
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 3), .completed)
            for name in ["A", "B"] where name != "B" { app.buttons[name].tap() }
            for name in ["A", "B"] { app.buttons[name].tap() }
            if app.buttons["Later"].exists { app.buttons["Later"].tap() }
        }

        func testGaps() {
            app.launchArguments += ["-reset", "YES"]
            app.launch()
            app.cells.element(boundBy: 3).tap()
            app.pickerWheels.element.adjust(toPickerWheelValue: "May")
            app.staticTexts["x"].press(forDuration: 2)
            XCUIDevice.shared.orientation = .landscapeLeft
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Buy")).firstMatch.tap()
            let n = app.cells.count
            XCTAssertEqual(n, 3)
            Mystery.poke()
        }
    }
    """#,
  "UITests/Base.swift": """
    import XCTest

    class BaseCase: XCTestCase {
        let app = XCUIApplication()
        override func setUp() {
            super.setUp()
            continueAfterFailure = false
            app.launch()
        }
        override func tearDown() { app.terminate() }
        func openBasket() -> BasketRobot {
            BasketRobot(app: app)
        }
    }

    struct BasketRobot {
        let app: XCUIApplication
        enum Page: String, CaseIterable {
            case basket
            case checkout = "Checkout screen"
            var identifier: String {
                switch self {
                case .basket: return "basket"
                case .checkout: return rawValue
                }
            }
        }
    }

    extension BasketRobot {
        @discardableResult
        func add(_ name: String, times: Int = 1, file: StaticString = #filePath) -> Self {
            let button = app.buttons["Add \\(name)"]
            button.waitToAppear()
            for _ in 0..<times { button.tap() }
            return self
        }
        @discardableResult
        func go(to page: Page) -> Self {
            guard page != .basket else { return self }
            app.buttons[page.identifier].tap()
            return self
        }
        @discardableResult func assertPage(_ page: Page) -> Self {
            XCTAssert(app.descendants(matching: .any)[page.identifier].exists); return self
        }
    }

    extension XCUIElement {
        func waitToAppear() { XCTAssertTrue(waitForExistence(timeout: 5)) }
    }
    """,
]

@Suite struct ImportXCUITestTests {
  private func run() throws -> SuiteImport {
    try withProject(suite) { root in
      let r = try XCUITestImporter.importSuite(at: root.appendingPathComponent("UITests"), target: ImportTarget(ios: "com.shop"))
      try checkInvariants(r)
      return r
    }
  }

  @Test func commonCalls() throws {
    let r = try run()
    #expect(r.playbooks.map(\.name) == ["ShopUITests"])
    #expect(r.helperFiles == ["Base.swift"])
    #expect(r.steps(in: "Background") == ["Given the app is launched"])
    #expect(r.steps(in: "Login shows home") == [
      "When I tap \"email\"", "And I enter \"jo@example.com\" into the \"email\" field", "And I enter \"${password}\" into the \"Password\" field",
      "And I tap \"Log in\"", "Then I should see \"Welcome\"", "And the \"total\" should be \"12 EUR\"", "When I swipe up", "And I tap the \"Basket\" tab",
    ])
    #expect(r.step("alerts.firstMatch")?.status == .unsupported)
    #expect(!r.playbooks[0].markdown.contains("hunter22"))
  }

  @Test func robotsExtensionsAndEnumsAreFollowed() throws {
    let r = try run()
    let robots = r.steps.filter { $0.scenario == "Robots" }
    #expect(robots.count == 1)
    #expect(robots[0].steps == ["Then I should see \"Add Tea \u{2013} green\"", "When I tap \"Add Tea \u{2013} green\"", "And I tap \"Add Tea \u{2013} green\"",
                                "And I tap \"Checkout screen\"", "Then I should be on the \"Checkout screen\" screen"])
    #expect(robots[0].status == .converted)
  }

  @Test func guardsWaitsAndLoops() throws {
    let r = try run()
    #expect(r.steps(in: "Guards and waits") == ["Then I should see \"first\"", "And I should not see \"Loading\"", "When I tap \"A\"", "And I tap \"B\""])
    #expect(r.step("for name in [\"A\", \"B\"] where")?.status == .unsupported)
    #expect(r.step("if app.buttons[\"Later\"]")?.reasons.first?.hasPrefix("only runs under a condition") == true)
  }

  @Test func nothingIsDroppedSilently() throws {
    let gaps = try run().steps.filter { $0.scenario == "Gaps" }
    #expect(gaps.count == 10)
    #expect(gaps.first { $0.source == "app.launch()" }?.status == .partial)
    #expect(gaps.first { $0.source.contains("BEGINSWITH") }?.status == .partial)
    for s in ["boundBy", "adjust", "press(", "orientation", "XCTAssertEqual(n", "Mystery"] {
      #expect(gaps.first { $0.source.contains(s) }?.status == .unsupported, "\(s)")
    }
  }

  @Test func names() {
    #expect(XCUITestImporter.words("testLoginShowsHome") == "Login shows home")
    #expect(XCUITestImporter.words("testOpenURLInApp") == "Open URL in app")
  }

  @Test func theParserNamesWhatItCannotRead() {
    let s = CodeParser.parse("let a = 1\nwhile x { y() }\nb.c()", .swift)
    #expect(s.count == 3)
    if case .unparsed = s[1].kind {} else { Issue.record("a while loop is not supported") }
    if case .expr(.call) = s[2].kind {} else { Issue.record("parsing goes on after it") }
  }
}
