# How the devices are driven

## iOS simulator

`Sources/DeviceKit/XCTestDriver.swift`, `IOSTestHelper.swift` and `companion/ios`.

- `simctl` starts, stops and installs apps, takes screenshots and opens links.
- A small **XCTest helper** runs next to the app and reads the element tree, taps, types and swipes. `understudy setup` builds it with your Xcode, once per Xcode version, into
  `~/Library/Application Support/Understudy/ios-reader`. The program and the helper talk over `127.0.0.1` with a token made for each start.
- No simulator window is needed, and no macOS permission.

Worth knowing before you change it:

- **Text** is set directly when the field is a plain text field, then read back. Fields of several lines are typed into with real key events, because an app is not told of text that is set from
  outside.
- **The hardware keyboard** is switched on during a run (`SimKeyboard`), so the on-screen one doesn't cover the app.
- **An alert can leave a moment without any elements.** The driver reads again for up to 1.5 s before it believes an empty screen; otherwise `I should not see "X"` could pass on nothing.
- **Whose screen is it?** After a crash the helper reads the home screen. The driver says so (`UITree.absence`), and the engine decides, does and checks nothing on such a screen
  (`Sources/Engine/AppPresence.swift`). A system prompt over the app doesn't count as absence.
- **XCTest never returns from reading an app that ends at that very moment**, and the helper answers nothing else after that. The driver watches the app's process, which is a process of the Mac, and
  replaces the helper after 5 s.
- **Starting an app** takes about 4 s for the demo app: 3 s are its own splash screen.
- `simctl pbcopy` has no effect on iOS 27.3, so there is no clipboard fallback.
- **Only one XCTest session** can run on a simulator at a time.
- Apple's Device Hub shuts down the simulators it started when it quits.

## Android emulator

`Sources/DeviceKit/AndroidADBDriver.swift`, `AndroidCompanion.swift` and `companion/android`.

- `adb` starts, stops and installs apps and takes screenshots.
- The **companion**, an accessibility service of our own, reads the tree and performs clicks and text entry. Without it the driver uses `uiautomator dump` and `input`.

| Median on the emulator | With the companion | Without |
|---|---|---|
| Read the screen | 3 ms | 2.0 s |
| Tap | 6 ms | 70 ms |
| Type into a field and read it back | 17 ms | 4.5 s |
| Settle after an action | 0.44 s | 0.56 s |
| The demo login | 7 s | 34 s |

Worth knowing before you change it:

- Right after a `uiautomator dump`, Android keeps accessibility services away for about 3 s. The driver waits for windows to come back before it falls back.
- The service has to be enabled again after every install, and an APK signed with another key can't replace the installed one.
- **Bump `VERSION` in `companion/android/build.sh`** with every change of behaviour; the Mac side installs a companion with another number again.
- **Has the app stopped?** (`AndroidProcess.swift`) Being in front proves nothing: after a crash Android may start the app again on the screen before. So the driver reads the crash log since the
  launch, with `pidof`, in one `adb` call. That takes about 0.2 s, so it runs while the driver waits for the screen to settle. Whose windows are on screen comes with every read, at no cost.
- Another app in front is not a fault on Android, only the launcher is. The system may even end the app behind a browser tab to save memory.
- `uiautomator` lists elements behind the keyboard. The driver closes the keyboard before it taps there.
- A physical phone is never picked by itself; it has to be named with `--device`. No physical device has been tried.
- React Native puts `testID` into the content description. `button-LOGIN` around the text "LOGIN" becomes the identifier.

## When is a screen still?

An action is done when the screen hasn't changed for 250 ms (`waitForSettle`). On iOS that is a comparison of small screenshots, on Android with the companion it is its events plus one more
read of the tree, because an animation can move elements without an event.
