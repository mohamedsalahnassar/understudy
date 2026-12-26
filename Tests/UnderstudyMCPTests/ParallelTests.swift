import Foundation
import Testing
import UnderstudyCore
@testable import UnderstudyCLI

@Suite struct ParallelTests {
  private func device(_ id: String, _ p: Platform = .ios, _ state: String = "booted") -> DeviceInfo { DeviceInfo(id: id, name: "name-\(id)", platform: p, osVersion: "1", state: state) }

  @Test func shardsAreCutTheSameWayEverywhere() throws {
    let p = try #require(try RunCommand.part("2/3")); #expect(p.i == 2 && p.n == 3)
    for bad in ["0/3", "4/3", "1", "a/b", "1/0", "-1/2"] { #expect(throws: (any Error).self) { try RunCommand.part(bad) } }
    #expect(throws: (any Error).self) { try RootCommand.parseAsRoot(["run", "a", "--parallel", "2", "--device", "x"]) }
    #expect(throws: (any Error).self) { try RootCommand.parseAsRoot(["run", "a", "--device", "x", "--device", "x"]) }
  }

  @Test func picksDevicesThatCanRunWhatThereIs() throws {
    let all = [device("a"), device("b", .ios, "shutdown"), device("c"), device("emulator-1", .android), device("PHONE", .android)]
    #expect(try DevicePool.pick(from: all, named: [], upTo: 2, platforms: [.ios]).map(\.id) == ["a", "c"])
    #expect(try DevicePool.pick(from: all, named: [], upTo: 2, platforms: [.ios, .android]).map(\.id) == ["emulator-1", "a"], "one of each first")
    #expect(try DevicePool.pick(from: all, named: [], upTo: 5, platforms: [.android]).map(\.id) == ["emulator-1"], "a phone has to be named")
    #expect(try DevicePool.pick(from: all, named: ["name-b", "PHONE"], upTo: 0, platforms: [.ios, .android]).map(\.id) == ["b", "PHONE"])
    #expect(throws: (any Error).self) { try DevicePool.pick(from: all, named: ["a", "name-a"], upTo: 0, platforms: [.ios]) }
    #expect(throws: (any Error).self) { try DevicePool.pick(from: all, named: ["a"], upTo: 0, platforms: [.android]) }
  }

  @Test func eachPlaybookIsRunOnceOnItsPlatform() {
    let q = WorkQueue([("1", .ios), ("2", .android), ("3", .ios)])
    #expect(q.next(for: .android) == "2" && q.next(for: .android) == nil && q.next(for: .ios) == "1" && q.next(for: .ios) == "3" && q.next(for: .ios) == nil)
  }
}
