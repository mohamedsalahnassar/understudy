import Testing
import UnderstudyCore
@testable import DeviceKit

/// A run without `--device` takes the first "booted" device (RunSession), so a real phone must never carry that state.
@Suite struct AndroidSelectionTests {
  private func device(_ serial: String, boot: String = "1", avd: String = "", kernelQemu: String = "", bootQemu: String = "") throws -> DeviceInfo {
    let p = try #require(AndroidADBProvider.Properties(output: "17\n\(boot)\nPixel 10\n\(avd)\n\(kernelQemu)\n\(bootQemu)\n"))
    return AndroidADBProvider.describe(serial: serial, properties: p)
  }

  @Test func emulatorsAreBooted() throws {
    let d = try device("emulator-5554", avd: "Pixel_Bench_37", bootQemu: "1")
    #expect(d.state == "booted"); #expect(d.name == "Pixel_Bench_37"); #expect(d.osVersion == "17")
    #expect(try device("emulator-5554").state == "booted")
    #expect(try device("localhost:5555", kernelQemu: "1").state == "booted")
    #expect(try device("localhost:5555", bootQemu: "1").state == "booted")
  }

  @Test func physicalDevicesAreNeverBooted() throws {
    for d in try [device("39171FDJH00ABC"), device("192.168.1.20:5555"), device("39171FDJH00ABC", kernelQemu: "0"), device("39171FDJH00ABC", bootQemu: "0")] {
      #expect(d.state == "connected"); #expect(d.name == "Pixel 10")
    }
  }

  @Test func automaticChoiceSkipsThePhoneListedFirst() throws {
    let phone = try device("39171FDJH00ABC"), emulator = try device("emulator-5554")
    func automatic(_ all: [DeviceInfo]) -> DeviceInfo? { all.first { $0.platform == .android && $0.state.lowercased() == "booted" } }
    #expect(automatic([phone, emulator])?.id == "emulator-5554")
    #expect(automatic([phone]) == nil)
  }

  @Test func stillBooting() throws {
    #expect(try device("emulator-5554", boot: "").state == "booting")
    #expect(try device("39171FDJH00ABC", boot: "").state == "booting")
    #expect(AndroidADBProvider.Properties(output: "17\n1\n") == nil)
  }
}
