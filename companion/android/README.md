# Android companion

An AccessibilityService that lets the host read the screen in a few milliseconds and act on nodes, instead of
`uiautomator dump` (about 2.2 s per snapshot). It is optional: without it the driver uses uiautomator, unchanged.

## Build

```
companion/android/build.sh      # -> companion/android/build/companion.apk  (git-ignored)
```

Plain `javac` -> `d8` -> `aapt2` -> `zipalign` -> `apksigner`; no Gradle. JDK 21 comes from `JAVA_HOME` (default
`/opt/homebrew/opt/openjdk@21/...`), the SDK from `ANDROID_HOME` (default `~/Library/Android/sdk`, build-tools 37.0.0, android-37.0).
The debug key is generated into `build/` and never committed. Package id: `<bundleIdentifier from config/brand.json>.companion`
(`-` becomes `_`); service `<package>/companion.TreeService`. Bump `VERSION` in `build.sh` and `AndroidCompanion.version`
together when the protocol or behaviour changes: the host reinstalls when `ping` reports another version.

## Install and enable (done by DeviceKit; by hand it is)

```
adb install -r companion/android/build/companion.apk
adb shell settings put secure enabled_accessibility_services <package>/companion.TreeService
adb shell settings put secure accessibility_enabled 1
adb forward tcp:0 localabstract:<package>        # prints the host port
```

Remove: `adb shell settings put secure enabled_accessibility_services ""` then `adb uninstall <package>`.
`<PREFIX>_ANDROID_COMPANION=off` (`UNDERSTUDY_` today) keeps the uiautomator path without touching the device.

## Protocol

The service listens on the abstract unix socket `<package>` (no network port, no permission). Line-delimited JSON, one
reply line per request line, replies always carry `"ok"`.

| Request | Reply |
|---|---|
| `{"op":"ping"}` | `{ok, version, sdk, pkg}` |
| `{"op":"tree"}` | `{ok, seq, rotation, widthPx, heightPx, ms, hidden, windows:[{w, type, layer, active, focused, pkg, root}]}`; windows topmost first, application windows only (plus a focused system dialog). `hidden`: how many of those gave no content; Android keeps permission prompts from ordinary accessibility services, so the driver reads them with `uiautomator dump` |
| `{"op":"events"}` | `{ok, nowMs, lastChangeMs, quietMs, count}`: device uptime of the last window-state/content/scroll/text event |
| `{"op":"click","path","b","c"}` | `{ok, ms, changes}` or `{ok:false, err}`; ACTION_CLICK on the node or its nearest clickable ancestor |
| `{"op":"setText","path","b","c","text"}` | `{ok, text, length, ms}`; ACTION_FOCUS then ACTION_SET_TEXT, then the node's refreshed text (a mask for password fields) |
| `{"op":"scroll","path","b","c","direction":"forward"\|"backward"}` | `{ok, ms}`; ACTION_SCROLL on the nearest scrollable |
| `{"op":"back"}` | `{ok}`; GLOBAL_ACTION_BACK |

Node keys: `c` class, `t` text, `d` content-desc, `r` resource-id, `h` hint, `b` `[l,t,r,b]` device pixels, `k` children;
booleans present only when true: `clk` clickable or long-clickable, `scr`, `chk` checkable, `chd` checked, `dis` disabled,
`foc`, `sel`, `pw` password. A node that is not visible to the user is `{"hid":true}`. The exception is Compose's wrapper around an ordinary View, which can say so while its content is on screen: it is read unless something visible beside it lies over it. A node's **path** is `"<window>.<child>.<child>…"`
by index in the last tree; `b` and `c` in an action make the companion answer `err:"stale"` instead of touching another node.
Text of a password field is never sent, only `•` repeated for its length.
