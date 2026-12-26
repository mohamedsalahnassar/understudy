// The importer is tested on a small WebdriverIO-style suite written for this test (no third-party code).
import Foundation
import Testing
import UnderstudyCore
@testable import PlaybookKit

private let files: [String: String] = [
  "package.json": "{}",
  "tests/features/shop.feature": """
    Feature: Shop
      Scenario Outline: Sign in
        Given I am on the <page> page
        When I sign in
        And I buy 3 "green apple" items
        Then nothing implements this

        Examples:
          | page   |
          | basket |
    """,
  "tests/steps/shop.steps.ts": #"""
    import {Given, When} from '@wdio/cucumber-framework'
    import Shop from '../screens/Shop.js';
    // Given('commented out', () => {})

    Given(/^I am on the (basket|home) page$/, async (page) => {
        await Shop.open();   // ")" in a comment and '}' in a string
        const brace = '} )';
    });

    When('I sign in', async () => {
        await Shop.signIn({user: 'jo@example.com', password: 'hunter2hunter2'});
    });

    When('I buy {int} {string} item(s)', async function (count, name) {
        await Shop.buy(count, name);
    });
    """#,
  "tests/screens/Shop.ts": """
    const SELECTORS = { SCREEN: '~Shop-screen' };
    class Shop extends Base {
        constructor () { super(SELECTORS.SCREEN); }
        get user () {return $('~input-user');}
        private get go () {return $('~button-GO');}
        async open () { await $('~Basket').click(); await this.waitForIsShown(true); }
        async signIn ({user, password}: {user: string; password: string;}) {
            await this.user.setValue(user);
            await this.go.click();
        }
        async buy (n: number, name: string): Promise<void> { await this.go.click(); }
    }
    export default new Shop();
    """,
]

private func suite() throws -> URL {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent("pk-import-\(UUID().uuidString)")
  for (path, content) in files {
    let url = root.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try content.write(to: url, atomically: true, encoding: .utf8)
  }
  return root
}

@Suite struct CucumberImporterTests {
  @Test func draftCarriesStepContext() throws {
    let root = try suite()
    defer { try? FileManager.default.removeItem(at: root) }
    let result = try CucumberImporter.importFeature(at: root.appendingPathComponent("tests/features/shop.feature"),
                                                    stepsDir: root.appendingPathComponent("tests/steps"),
                                                    meta: PlaybookMeta(id: ""))
    let c = result.coverage
    #expect(c.map(\.matched) == [true, true, true, false])
    #expect(c[0].definition == "tests/steps/shop.steps.ts:5")
    #expect(c[0].arguments == ["basket"])
    #expect(c[0].selectors == ["Shop.open -> ~Basket, ~Shop-screen"])
    #expect(c[1].selectors == ["Shop.signIn -> ~input-user, ~button-GO"])
    #expect(c[2].arguments == ["3", "\"green apple\""])
    #expect(c[2].calls == ["Shop.buy"])
    #expect(result.warnings.contains { $0.contains("no step definition matches \"nothing implements this\"") })
    #expect(result.warnings.contains { $0.contains("credential") })
    #expect(!result.markdown.contains("hunter2"))
    #expect(!result.markdown.contains(root.path), "absolute paths must not be written")

    let p = try PlaybookParser.parse(text: result.markdown, path: "shop.feature.md")
    #expect(p.meta.id == "shop")
    #expect(p.meta.source == "tests/features/shop.feature")
    #expect(p.scenarios.map(\.name) == ["Sign in [row 1]"])
    #expect(p.scenarios[0].steps.count == 4)
    #expect(p.meta.notes?.contains("~button-GO") == true)
    #expect(p.meta.notes?.contains("await Shop.signIn") == true)
  }

  @Test func withoutStepsItIsAVerbatimConversion() throws {
    let root = try suite()
    defer { try? FileManager.default.removeItem(at: root) }
    let result = try CucumberImporter.importFeature(at: root.appendingPathComponent("tests/features/shop.feature"),
                                                    stepsDir: nil, meta: PlaybookMeta(id: "s", app: ["ios": "a.b"]))
    #expect(result.coverage.count == 4)
    #expect(result.warnings.isEmpty)
    #expect(try PlaybookParser.parse(text: result.markdown, path: "s.feature.md").meta.notes == nil)
  }

  @Test func missingStepsDirectoryIsAnError() throws {
    let root = try suite()
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(throws: UnderstudyError.self) {
      try CucumberImporter.importFeature(at: root.appendingPathComponent("tests/features/shop.feature"),
                                         stepsDir: root.appendingPathComponent("nope"), meta: PlaybookMeta(id: ""))
    }
  }

  @Test func cucumberExpressions() throws {
    func matches(_ expression: String, _ text: String) throws -> Bool {
      let re = try NSRegularExpression(pattern: StepDefinitionScanner.cucumberExpression(expression))
      return re.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }
    #expect(try matches("I have {int} cucumber(s) in my belly/stomach", "I have 1 cucumber in my stomach"))
    #expect(try matches("I have {int} cucumber(s) in my belly/stomach", "I have 42 cucumbers in my belly"))
    #expect(try !matches("I have {int} cucumber(s)", "I have many cucumbers"))
    #expect(try matches("I pay {float} {word}", "I pay 9.50 EUR"))
    #expect(try matches("the {flight} is late (again)?", "the LH 12 is late ?"))
    #expect(try !matches("exact", "not exact"))
  }
}
