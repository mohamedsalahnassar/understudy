import Foundation
import Testing
import UnderstudyCore
@testable import Engine

/// Review item 14: a scenario that checked nothing proves nothing.
@Suite struct AssertionCountTests {
  static func acting(_ text: String = "I tap \"OK\"", tags: [String] = []) -> Playbook {
    var p = Bench.playbook(when: ["I tap \"Menu\""], then: [text]); p.scenarios[0].tags = tags; return p
  }
  static let d = { PosterDevice(numbered([part("button", "Menu", 0, 0), part("button", "OK", 0, 60)])) }

  @Test func aScenarioThatOnlyActsDoesNotPass() async throws {
    let b = Bench(), r = try await b.run(on: Self.d(), Self.acting())
    #expect(r.status == .error)
    #expect(r.scenarios[0].status == .error)
    let last = try #require(r.scenarios[0].steps.last)
    #expect(last.status == .error && last.message?.contains("checked nothing") == true, "\(last.message ?? "")")
    // It is the playbook's fault, not the device's: later scenarios still run.
    var two = Self.acting(); two.scenarios.append(Bench.playbook(when: [], then: ["I should see \"OK\""]).scenarios[0])
    #expect(try await b.run(on: Self.d(), two).scenarios.map(\.status) == [.error, .passed])
  }

  @Test func aPreconditionIsNotACheck() async throws {
    let b = Bench()
    var p = Self.acting(); p.scenarios[0].steps[0] = PlaybookStep(keyword: .given, effectiveKeyword: .given, text: "I should see \"Menu\"", line: 1)
    #expect(try await b.run(on: Self.d(), p).status == .error)
  }

  @Test func unlessItSaysSo() async throws {
    for tags in [["@action-only"], ["action-only"]] { #expect(try await Bench().run(on: Self.d(), Self.acting(tags: tags)).status == .passed) }
    var p = Self.acting(); p.meta.tags = ["action-only"]
    #expect(try await Bench().run(on: Self.d(), p).status == .passed)
    #expect(try await Bench().run(on: Self.d(), Self.acting("I should see \"OK\"")).status == .passed)
  }
}
