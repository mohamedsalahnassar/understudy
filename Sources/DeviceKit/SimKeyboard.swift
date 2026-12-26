// The simulator's "hardware keyboard connected" switch, the one of the Simulator's I/O menu. While it is on, no keyboard
// covers the lower half of the screen when a field has the focus. `simctl` has no command for it, so this asks
// CoreSimulator, which is what `simctl` itself uses. Never a reason for a run to fail: false means nothing was changed.
import Foundation
import UnderstudyCore

enum SimKeyboard {
  private static let lock = NSLock()
  private static var connected: Set<String> = []

  /// Connects one until this process ends. Counts for apps launched afterwards.
  static func connect(_ udid: String, developerDir: String) -> Bool {
    // Off first: a device that already says "on" may have forgotten it.
    guard set(udid, false, developerDir), set(udid, true, developerDir) else { return false }
    lock.withLock {
      if connected.isEmpty { directory = developerDir; atexit { SimKeyboard.disconnectAll() } }
      connected.insert(udid)
    }
    return true
  }
  private static var directory = ""
  private static func disconnectAll() { for u in connected { _ = set(u, false, directory) } }

  private static func set(_ udid: String, _ on: Bool, _ developerDir: String) -> Bool {
    typealias Context = @convention(c) (AnyObject, Selector, NSString, UnsafeMutablePointer<NSError?>?) -> Unmanaged<NSObject>?
    typealias DeviceSet = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Unmanaged<NSObject>?
    typealias Switch = @convention(c) (AnyObject, Selector, ObjCBool, UInt8, UnsafeMutablePointer<NSError?>?) -> ObjCBool
    let context = NSSelectorFromString("sharedServiceContextForDeveloperDir:error:"), set = NSSelectorFromString("defaultDeviceSetWithError:")
    let turn = NSSelectorFromString("setHardwareKeyboardEnabled:keyboardType:error:")
    guard dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW) != nil,
          let c: AnyClass = NSClassFromString("SimServiceContext"), let m = class_getClassMethod(c, context),
          let ctx = unsafeBitCast(method_getImplementation(m), to: Context.self)(c, context, developerDir as NSString, nil)?.takeUnretainedValue(),
          ctx.responds(to: set), let devices = unsafeBitCast(ctx.method(for: set)!, to: DeviceSet.self)(ctx, set, nil)?.takeUnretainedValue(),
          devices.responds(to: NSSelectorFromString("devices")), let all = devices.value(forKey: "devices") as? [NSObject],
          let device = all.first(where: { $0.responds(to: NSSelectorFromString("UDID")) && ($0.value(forKey: "UDID") as? NSUUID)?.uuidString == udid }),
          let t = class_getInstanceMethod(type(of: device), turn), method_getTypeEncoding(t).map({ String(cString: $0) }) == "B32@0:8B16C20^@24" else { return false }
    return unsafeBitCast(method_getImplementation(t), to: Switch.self)(device, turn, ObjCBool(on), 0, nil).boolValue
  }
}
