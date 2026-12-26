import Foundation
import Testing
import UnderstudyCore
@testable import PlaybookKit

private let feature = #"""
# A leading comment
@shop
Feature: Basket
  As a shopper
  I want a basket

  Background:
    Given the app is launched

  # about the next scenario
  @smoke @slow
  Scenario: Add items
    * I open the shop
    When I add the following
      | item  | note       |
      | apple | a \| b \\  |
      | pear  |            |
    And I send
      """json
      {"q": 1}
        ```
      """
    Then I should see "2 items"

  Rule: Discounts

    Background:
      Given a discount exists

    Scenario Outline: <code> off
      When I enter "<code>" into the "Code" field
      Then I should see "<total>"

      Examples: known codes
        | code | total |
        | A    | 9     |
        | B    | 8     |
"""#

private func compiled(_ text: String, _ path: String) throws -> [PlaybookScenario] {
  try PlaybookParser.parse(text: text, path: path).scenarios
}

/// Everything that survives a conversion: line numbers move, and `*` has no Markdown form.
private func shape(_ scenarios: [PlaybookScenario]) -> [String] {
  scenarios.map { s in
    "\(s.name) \(s.tags) " + s.steps.map { "\($0.effectiveKeyword) \($0.text) \($0.dataTable ?? []) \($0.docString ?? "-")" }.joined(separator: "; ")
  }
}

@Suite struct ConverterTests {
  @Test func featureToMarkdownKeepsEverything() throws {
    let md = PlaybookConverter.featureToMarkdown(feature, meta: PlaybookMeta(id: "basket", app: ["ios": "a.b"], platforms: [.ios],
                                                                            data: ["pw": "secret:x"], notes: "Remember the milk."))
    let p = try PlaybookParser.parse(text: md, path: "basket.feature.md")
    #expect(p.meta.id == "basket")
    #expect(p.meta.app == ["ios": "a.b"])
    #expect(p.meta.data == ["pw": "secret:x"])
    #expect(p.meta.notes == "Remember the milk.")
    #expect(shape(p.scenarios) == shape(try compiled(feature, "basket.feature")))
    for expected in ["`@smoke` `@slow`", "# Feature: Basket", "## Rule: Discounts", "### Scenario Outline: <code> off",
                     "#### Examples: known codes", "<!-- about the next scenario -->", "* Given I open the shop"] {
      if expected == "* Given I open the shop" {
        #expect(md.contains("* And I open the shop") || md.contains("* Given I open the shop"))
      } else {
        #expect(md.contains(expected), "\(expected) missing from\n\(md)")
      }
    }
  }

  @Test func roundTripThroughMarkdownAndBack() throws {
    let md = PlaybookConverter.featureToMarkdown(feature, meta: PlaybookMeta(id: "basket"))
    let back = try PlaybookConverter.markdownToFeature(md)
    #expect(shape(try compiled(back, "back.feature")) == shape(try compiled(feature, "basket.feature")))
    for expected in ["# A leading comment", "@smoke @slow", "Rule: Discounts", "# about the next scenario", "I want a basket",
                     "\"\"\"json"] {
      #expect(back.contains(expected), "\(expected) missing from\n\(back)")
    }
    // A second pass is stable.
    let again = try PlaybookConverter.markdownToFeature(PlaybookConverter.featureToMarkdown(back, meta: PlaybookMeta(id: "basket")))
    #expect(again == back)
  }

  @Test func idDefaultsToTheFeatureName() throws {
    let md = PlaybookConverter.featureToMarkdown("Feature: My Basket\n", meta: PlaybookMeta(id: ""))
    #expect(md.contains("id: \"my-basket\"") || md.contains("id: my-basket"))
  }

  @Test func unparsableInputIsKeptAndDoesNotValidate() throws {
    let md = PlaybookConverter.featureToMarkdown("not gherkin at all", meta: PlaybookMeta(id: ""))
    #expect(md.contains("conversion failed"))
    #expect(md.contains("> not gherkin at all"))
    #expect(throws: UnderstudyError.self) { try PlaybookConverter.markdown(fromFeature: "nope", meta: PlaybookMeta(id: "")) }
  }

  @Test func frontMatterQuotingSurvivesAwkwardValues() throws {
    let values = ["true", "null", "007", "1e3", "a: b", "# no", "\"quoted\"", "back\\slash", "two\nlines", "Test1234!", "émoji 🎉", ""]
    let data = Dictionary(uniqueKeysWithValues: values.enumerated().map { ("k\($0.offset)", $0.element) })
    let md = PlaybookConverter.featureToMarkdown("Feature: F\n", meta: PlaybookMeta(id: "f", title: "A \"B\": c", data: data))
    let meta = try PlaybookParser.parse(text: md, path: "f.feature.md").meta
    #expect(meta.data == data)
    #expect(meta.title == "A \"B\": c")
  }
}
