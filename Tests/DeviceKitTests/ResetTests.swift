import Foundation
import Testing
@testable import DeviceKit

@Suite struct ResetTests {
  @Test func onlyThisSimulatorsAppGroupContainersAreEmptied() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("reset-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let group = root.appendingPathComponent("CoreSimulator/Devices/ABC/data/Containers/Shared/AppGroup/1")
    try FileManager.default.createDirectory(at: group.appendingPathComponent("Library"), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: group.appendingPathComponent("Library/store.sqlite"))
    try Data("x".utf8).write(to: group.appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist"))
    let out = "group.a\t\(group.path)\ngroup.b\t/Users/someone/Documents\ngroup.c\t\(group.path)/../../../../../../OTHER/data\n"
    let found = SimulatorApp.groupContainers(out, device: "ABC")
    #expect(found.map(\.lastPathComponent) == ["1"])
    found.forEach(SimulatorApp.empty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: group.path) == [".com.apple.mobile_container_manager.metadata.plist"])
  }
}

@Suite struct ResetPreferenceTests {
  private func root() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("reset-\(UUID().uuidString)/CoreSimulator/Devices/ABC/data/Containers")
  }

  @Test func everyDomainOfTheAppIsNamedEvenWithoutAFile() throws {
    let containers = root()
    let data = containers.appendingPathComponent("Data/Application/1"), group = containers.appendingPathComponent("Shared/AppGroup/2")
    try FileManager.default.createDirectory(at: data.appendingPathComponent("Library/Preferences"), withIntermediateDirectories: true)
    try Data("x".utf8).write(to: data.appendingPathComponent("Library/Preferences/com.sdk.thing.plist"))
    let groups = SimulatorApp.appGroups("group.a\t\(group.path)\n", device: "ABC")
    let domains = SimulatorApp.preferenceDomains(appId: "com.example.app", data: SimulatorApp.dataContainer(data.path + "\n", device: "ABC"), groups: groups)
    #expect(domains.map(\.lastPathComponent) == ["com.example.app", "com.sdk.thing", "group.a"])
    #expect(domains.allSatisfy { $0.path.contains("/CoreSimulator/Devices/ABC/data/Containers/") })
  }

  @Test func nothingOutsideThisSimulatorsContainersIsADataContainer() {
    let base = "/x/CoreSimulator/Devices/ABC/data/Containers"
    for path in ["", "/Users/someone", base + "/Data/Application/", base + "/Data/Application/1/../../../..",
                 base + "/Shared/AppGroup/1", "/x/CoreSimulator/Devices/OTHER/data/Containers/Data/Application/1"] {
      #expect(SimulatorApp.dataContainer(path, device: "ABC") == nil, "\(path)")
    }
  }

  @Test func aDataContainerKeepsItsStandardFolders() throws {
    let data = root().appendingPathComponent("Data/Application/1")
    defer { try? FileManager.default.removeItem(at: data) }
    for folder in ["Documents", "tmp", "Library/Preferences", "Library/Caches"] {
      try FileManager.default.createDirectory(at: data.appendingPathComponent(folder), withIntermediateDirectories: true)
      try Data("x".utf8).write(to: data.appendingPathComponent(folder + "/f"))
    }
    SimulatorApp.emptyData(data)
    for folder in ["Documents", "tmp", "Library/Preferences", "Library/Caches"] {
      #expect(try FileManager.default.contentsOfDirectory(atPath: data.appendingPathComponent(folder).path).isEmpty, "\(folder)")
    }
  }
}
