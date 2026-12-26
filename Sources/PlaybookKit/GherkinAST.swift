// Lossless-enough syntax tree shared by the parser, the compiler to `Playbook`, and the converters.
import Foundation
import UnderstudyCore

/// Which Gherkin surface syntax a text is written in.
public enum GherkinSyntax: String, Sendable {
  case classic   // `.feature`
  case markdown  // `.feature.md` (Markdown with Gherkin)
}

struct GTag { var name: String; var line: Int }

struct GDocString {
  var content: String
  var mediaType: String
  var line: Int
}

struct GStep {
  var keyword: String          // as written, without the trailing space: "Given", "*", "Soit"
  var category: StepKeyword
  var text: String
  var line: Int
  var comments: [String] = []
  var docString: GDocString?
  var table: [[String]]?
}

struct GExamples {
  var comments: [String] = []
  var tags: [GTag] = []
  var keyword: String
  var name: String
  var description: [String] = []
  var rows: [[String]] = []    // first row is the header
  var rowLines: [Int] = []
  var line: Int
}

struct GBackground {
  var comments: [String] = []
  var keyword: String
  var name: String
  var description: [String] = []
  var steps: [GStep] = []
  var line: Int
}

struct GScenario {
  var comments: [String] = []
  var tags: [GTag] = []
  var keyword: String
  var name: String
  var description: [String] = []
  var steps: [GStep] = []
  var examples: [GExamples] = []
  var line: Int
}

struct GRule {
  var comments: [String] = []
  var tags: [GTag] = []
  var keyword: String
  var name: String
  var description: [String] = []
  var background: GBackground?
  var scenarios: [GScenario] = []
  var line: Int
}

struct GFeature {
  var language: String
  var comments: [String] = []
  var tags: [GTag] = []
  var keyword: String
  var name: String
  var description: [String] = []
  var background: GBackground?
  var scenarios: [GScenario] = []
  var rules: [GRule] = []
  var line: Int
}

struct GDocument {
  var feature: GFeature?
  var trailingComments: [String] = []
}
