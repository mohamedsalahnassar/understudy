import Testing
import UnderstudyCore
@testable import DeviceKit

@Suite struct AndroidProcessTests {
  static let java = """
  --------- beginning of crash
  12-29 08:31:35.514  3686  3690 E AndroidRuntime: FATAL EXCEPTION: main
  12-29 08:31:35.514  3686  3690 E AndroidRuntime: Process: a.shop, PID: 3686
  12-29 08:31:35.514  3686  3690 E AndroidRuntime: java.lang.RuntimeException: Unable to start activity
  12-29 08:31:35.514  3686  3690 E AndroidRuntime: \tat android.app.ActivityThread.main(ActivityThread.java:9523)
  12-29 08:31:35.514  3686  3690 E AndroidRuntime: Caused by: java.lang.IllegalStateException: the cart is empty
  12-29 08:31:35.514  3686  3690 E AndroidRuntime: \tat java.util.Objects.requireNonNull(Objects.java:1)
  12-29 08:31:35.514  3686  3690 E AndroidRuntime: \tat a.shop.Cart.total(Cart.java:12)
  12-29 08:31:36.000  4000  4000 E AndroidRuntime: Process: b, PID: 4000
  """
  static let native = """
  12-29 08:31:35.514  5000  5000 F DEBUG   : pid: 3686, tid: 3686, name: a.shop  >>> a.shop <<<
  12-29 08:31:35.514  5000  5000 F DEBUG   : signal 11 (SIGSEGV), code 1 (SEGV_MAPERR), fault addr 0x0
  """

  @Test func theReasonOfACrash() throws {
    let crash = try #require(AndroidProcess.crash(of: "a.shop", in: Self.java))
    #expect(crash.count == 7)                                                        // nothing about the other app
    #expect(AndroidProcess.summary(crash, app: "a.shop") == "java.lang.IllegalStateException: the cart is empty, in a.shop.Cart.total(Cart.java:12)")
    let signal = try #require(AndroidProcess.crash(of: "a.shop", in: Self.native))
    #expect(AndroidProcess.summary(signal, app: "a.shop").hasPrefix("signal 11 (SIGSEGV)"))
    #expect(AndroidProcess.crash(of: "a", in: Self.java) == nil && AndroidProcess.crash(of: "a.shop", in: "Process: a.shop:remote, PID: 1") == nil)
  }

  @Test func whatTheDeviceAnswers() {
    #expect(AndroidProcess(answer: "3686\n==\n", app: "a.shop") == AndroidProcess(running: true, crashed: false))
    #expect(AndroidProcess(answer: "==\n" + Self.java, app: "a.shop") == AndroidProcess(running: false, crashed: true))
    #expect(AndroidProcess(answer: "error: device offline", app: "a.shop") == nil)
  }

  @Test func theLaunchIsKnownToTheMillisecond() {
    #expect(AndroidProcess.time("12-29 08:49:04.790581161") == "12-29 08:49:04.790")
    #expect(AndroidProcess.time("12-29 08:49:04.%N") == "12-29 08:49:04.000" && AndroidProcess.time("12-29 08:49:04") == "12-29 08:49:04.000")
  }

  @Test func whetherTheScreenIsTheApps() {
    let alive = AndroidProcess(running: true, crashed: false), ended = AndroidProcess(running: false, crashed: false)
    func absence(_ shown: Set<String>, _ p: AndroidProcess?) -> AppAbsence? { AndroidProcess.absence(of: "app", shown: shown, home: "home", process: p) }
    #expect(absence(["app"], alive) == nil && absence(["app", "home"], alive) == nil)
    #expect(absence(["home"], alive) == .inBackground && absence(["home"], nil) == .inBackground)
    #expect(absence(["home"], ended) == .notRunning && absence(["android"], ended) == .notRunning)
    // A browser tab, the file picker, a permission prompt: that can be right, also when the system has freed the app's memory.
    #expect(absence(["com.android.chrome"], alive) == nil && absence(["com.android.chrome"], ended) == nil)
    // Android has started the crashed app again.
    #expect(absence(["app"], AndroidProcess(running: true, crashed: true)) == .notRunning)
    #expect(absence([], ended) == nil)
  }
}
