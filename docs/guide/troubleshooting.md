# Troubleshooting

Start with `understudy doctor`. Then read the failing step's message in `report.html`.

## The iOS test helper does not build or start

`understudy setup` builds it and says why it didn't. The usual reasons: Xcode was never opened after an update (open it once, or run
`sudo xcodebuild -runFirstLaunch`), or `xcode-select -p` points to the command line tools instead of Xcode. The build's log is
`~/Library/Application Support/Understudy/ios-reader/<key>/build.log`.

If another UI test (from Xcode, or another tool) runs on the same simulator, one of the two is stopped. Use another simulator.

## The first run after an installation takes a minute longer

macOS prepares its text recognition when a program uses it the first time. `understudy setup` does that ahead.

## `no booted ios device` or `no booted android device`

Boot a simulator (`xcrun simctl boot "<name>"`) or start an emulator, or pass `--device`. `understudy devices` lists
them.

## Android

| Message | Fix |
|---|---|
| `adb not found; install the Android SDK or set ANDROID_HOME` | [Install](install.md#android-optional) |
| `no iOS simulator with id or name emulator-5554` | Add `--platform android` |
| `front-matter has no app id for android` | Add `android: <package>` under `app` |
| `is unauthorized` or `is offline` | Accept the USB debugging prompt on the device, or reconnect it |
| `[app.notInstalled]` | Install the `.apk`, or set `UNDERSTUDY_APP_UNDER_TEST` to it |
| `uiautomator could not read the screen` | Something keeps animating, or another automation tool is connected. Stop that tool |
| `adb can only type ASCII text` | Use ASCII test data; other text is not supported yet |

## `launched but showed no accessibility elements` (empty UI tree)

Some apps and screens expose nothing to accessibility: custom-drawn views, some games, or a screen still loading.
Check the screenshot in `steps/`. Give views accessibility labels in your app; that is the lasting fix. Under `local`
the vision model can find targets on the screenshot, but checks need readable text or a judge.

## A step says `elementNotFound`

- Read the whole message: it lists why each lane gave up, including model errors.
- Use the exact visible text, with its capitals. In React Native, prefer text over `testID` for buttons.
- `the target does not seem to be on screen` or `says the target is not on screen`: a local model pointed at something that has
  nothing to do with the step. If the target is there under another name, use that name in the step.
- `(no model lane is enabled under policy offline)`: the step is not in
  [phrasebook form](playbooks.md#steps-that-need-no-model). Rephrase it, or use `--policy local`.
- On Android an open keyboard is closed before the tap. On iOS the on-screen keyboard stays away during a run.

## A step says `appStopped` or `appNotInFront`

- `appStopped`: the app is no longer running. If it crashed, the message names the reason, and `steps/NNN.crash.ips` (iOS, opens in Xcode) or
  `NNN.crash.txt` (Android) is the full report.
  No reason means that no crash report turned up within some seconds: something closed the app.
- `appNotInFront`: the app runs, but something else is on screen: on iOS any other app, for example Safari after a tap on a link, because other apps
  can't be read there; on Android only the home screen. A step that starts the app brings it back.

On Android another app in front (a browser tab, the file picker) can be part of the flow, so steps and checks go on there. Keep in mind that
`I should not see "X"` is then about that app.

## A step says `unexpectedScreen`: a pop-up is in the way

The message quotes the pop-up and its buttons. If it belongs to the flow, add a step for it (`I tap "Allow"`). If it doesn't,
say in the front-matter what to do with it:

```yaml
interruptions:
  "access your camera": accept
  "Summer sale": dismiss
```

All rules are in the [playbook format](../spec/PLAYBOOK_FORMAT.md#interruptions). A step that closed a pop-up and went on passes
with the mark `unexpectedScreen` in the report, next to the button that was pressed and a picture of the pop-up. Button names are recognised in English only. In
another language only a pop-up with a single button can be handled, and it has to be named. Pop-ups with a text field, and pages
drawn inside the app to look like one, may not be recognised.

## A system prompt was already open before the run started

A permission prompt survives a restart of the app, so one that an earlier run left open would block every step. Harmless ones
(notifications, tracking, rating) are refused and reported. For any other, answer it on the device, or name it under
`interruptions`. The run ends with exit code 2 until then. `a system prompt is open after the last step` means the same
for a prompt this run caused: the step passed, but the next run would meet the prompt.

## Typing fails: the field did not take the text

The text is set directly, then read back; if that fails it is typed on the keyboard. A field that reformats what is typed (a phone number, for example) reports
something else and fails. There is no clipboard fallback: `simctl pbcopy` has no effect on iOS 27.3.

## Model server not starting

| Message | Fix |
|---|---|
| `no Python at …` | [`understudy setup --models`](install.md#local-models-optional), or set `UNDERSTUDY_PYTHON` |
| `server.py not found` | Set `UNDERSTUDY_SIDECAR` to `sidecar/server.py` |
| `port 8765 is in use by something that is not the model sidecar` | Set `UNDERSTUDY_SIDECAR_PORT` |
| `the server exited with status …` or `did not answer /health within 30 s` | Read `~/Library/Application Support/Understudy/sidecar.log`; usually a model that was not downloaded |

The first call after a model loads is slow (several seconds).

## ChatGPT limits and Codex errors

- `the ChatGPT usage limit is reached`: wait for your plan's limit to reset, or use `--policy local`.
- `the codex CLI was not found`: install it or set `UNDERSTUDY_CODEX`.
- Sign-in errors: run `codex login`.
- `codex exec took more than 120 s`: try again, or use `local`.

When a step cannot do without the model, the run ends with an infrastructure error, [exit code 2](running.md#exit-codes).

## A run passes once and fails on replay, or the reverse

`understudy memory clear <playbook-id>` and run again. A free-form check is judged by a model whenever the screen
differs from one it approved before, and the answer can vary; rewrite it as `I should see "…"`.

## Old data keeps coming back with `reset`

iOS only: set `UNDERSTUDY_APP_UNDER_TEST` to your `.app`; otherwise reset only restarts the app, and the run logs a
warning. On Android, reset always clears the app's data.
