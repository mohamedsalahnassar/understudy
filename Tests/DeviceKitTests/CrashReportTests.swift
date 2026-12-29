import Foundation
import Testing
@testable import DeviceKit

@Suite struct CrashReportTests {
  private let body = """
  {"procName":"Shop","procPath":"/Users/USER/Library/Developer/CoreSimulator/Devices/SIM-1/data/Shop.app/Shop","faultingThread":1,
   "exception":{"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},"usedImages":[{"name":"libswiftCore.dylib"},{"name":"Shop"}],
   "threads":[{"frames":[]},{"frames":[{"imageIndex":0,"symbol":"_assertionFailure(_:)"},{"imageIndex":1,"symbol":"Cart.total()","sourceFile":"Cart.swift","sourceLine":12}]}]}
  """
  private func folder(_ files: [String: String]) throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("crash-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    for (name, text) in files { try Data(text.utf8).write(to: d.appendingPathComponent(name)) }
    return d
  }
  private func newest(_ d: URL, app: String = "a.shop", device: String = "SIM-1", since: Date = .distantPast) async -> String? {
    await CrashReports.newest(of: app, device: device, since: since, in: d, waitMs: 0)?.summary
  }

  @Test func onlyTheReportOfThisAppOnThisSimulatorSinceItsLaunch() async throws {
    let d = try folder(["Shop-1.ips": "{\"bundleID\":\"a.shop\"}\n" + body, "Other.ips": "{\"bundleID\":\"b\"}\n" + body, "broken.ips": "x"])
    defer { try? FileManager.default.removeItem(at: d) }
    #expect(await newest(d) == "EXC_BREAKPOINT, SIGTRAP, in Cart.total() (Cart.swift:12)")
    #expect(await newest(d, app: "c") == nil)
    #expect(await newest(d, device: "SIM-2") == nil)
    #expect(await newest(d, since: Date().addingTimeInterval(60)) == nil)
  }

  @Test func whatTheRuntimeSaidComesFirst() {
    let said: [String: Any] = ["asi": ["libswiftCore.dylib": ["Shop/Cart.swift:12: Fatal error: the cart is empty\n"]], "exception": ["type": "EXC_BREAKPOINT"]]
    #expect(CrashReports.summary(said) == "Shop/Cart.swift:12: Fatal error: the cart is empty")
    #expect(CrashReports.summary([:]) == "no reason given")
  }
}
