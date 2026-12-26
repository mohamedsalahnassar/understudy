# Quickstart: log in to the demo app

You will run the WebdriverIO native demo app (MIT licence) through its login test, then run it again from memory.
Do [Install](install.md) first. The demo playbooks and scripts are in the repository, so clone it and run the commands in its folder:

```bash
git clone https://github.com/mohamedsalahnassar/understudy && cd understudy
```

Steps 1 to 8 use an iOS simulator; [Android](#android) runs the same playbooks on an emulator.

## 1. Fetch the demo app and its original tests

```bash
scripts/fetch-subjects.sh
```

It downloads into `vendor/` (ignored by git). When the files are already there it prints:

```
subjects ready:
wdiodemoapp.app
vendor/appium-boilerplate/tests/features/login.feature
vendor/appium-boilerplate/tests/features/signup.feature
```

## 2. Boot a simulator and install the app

```bash
understudy devices                  # find the UDID of an iOS 27 simulator
scripts/boot-sim.sh <udid>          # boots it and installs the demo app
understudy devices --booted
```

It prints, for example:

```
DD561AD1-86F3-4233-84A1-6A231D50CC22  booted    ios 27.3  iPhone-17
```

Without a UDID, `scripts/boot-sim.sh` uses the simulator called `iPhone-17`, and stops if there is none.

## 3. Check the playbook

```bash
understudy validate playbooks/wdio/*.feature.md
```

```
✓ playbooks/wdio/forms-buttons.feature.md
✓ playbooks/wdio/forms.feature.md
✓ playbooks/wdio/login-wrong-message.feature.md
✓ playbooks/wdio/login.feature.md
✓ playbooks/wdio/signup.feature.md
```

## 4. Run it

```bash
understudy run playbooks/wdio/login.feature.md --policy offline
```

`offline` uses no model at all, which is enough here because every step is written in
[phrasebook form](playbooks.md#steps-that-need-no-model).

What it prints:

```
Run 20261220-061924-wdio-login on iPhone-17 (ios 27.3)

Scenario: Successful Login
  [info] launched org.wdiodemoapp in 6994 ms
✓ 01 L0h  Given the app is launched  38 ms
✓ 02 L0h  And I tap the "Login" tab  529 ms
✓ 03 L0h  Then I should see "Login / Sign up Form"  0 ms
✓ 04 L0h  When I enter "test@webdriver.io" into the "input-email" field  1136 ms
✓ 05 L0h  And I enter "••••" into the "input-password" field  492 ms
✓ 06 L0h  And I tap "LOGIN"  1685 ms
✓ 07 L0h  Then I should see "Success"  0 ms
✓ 08 L0h  When I tap "OK"  934 ms
✓ 09 L0h  Then I should not see "You are logged in!"  1 ms

PASSED  Login: 1/1 scenarios passed in 12.3 s
model calls: 0, memory hits: 0
```

`L0h` means plain pattern matching, no model. The terminal output also prints the run folder; open the report:

```bash
open .understudy/runs/<run folder>/report.html
```

## 5. Run it again, from memory

```bash
understudy run playbooks/wdio/login.feature.md --policy offline --expect-zero-model-calls
```

In the acceptance run the replay passed with **0 model calls and 6 memory hits** (one per action step) in 9.0 s.
`--expect-zero-model-calls` makes the run stop with an error if any step would need a model.

Replay is not much faster here, because the first run used no model either and the app's own animations take most
of the time.

See what was learned:

```bash
understudy memory show wdio-login
```

```
Scenario: Successful Login
  the app is launched  →  launch  [learned from L0h, 1 hits]
  I tap the "Login" tab  →  tap tab "Login"  [learned from L0h, 1 hits]
  I enter "test@webdriver.io" into the "input-email" field  →  type id=input-email  [learned from L0h, 1 hits]
  I enter "${password}" into the "input-password" field  →  type id=input-password  [learned from L0h, 1 hits]
  I tap "LOGIN"  →  tap text "LOGIN"  [learned from L0h, 1 hits]
  I tap "OK"  →  tap button "OK"  [learned from L0h, 1 hits]
```

## 6. See a real failure

```bash
understudy run playbooks/wdio/login-wrong-message.feature.md --policy offline
echo $?        # 1
```

This playbook expects a greeting the app never shows. The end of its output in the acceptance run:

```
✓ 07 L0h  Then I should see "Success"  0 ms
✗ 08 L0h  And I should see "Welcome back, tester!"  3179 ms
        assertionFailed: "Welcome back, tester!" is not on screen

FAILED  Login with a wrong expectation: 0/1 scenarios passed in 11.8 s
model calls: 0, memory hits: 0
```

## 7. Can this test fail at all?

```bash
understudy prove playbooks/wdio/login.feature.md
```

It runs the login twice, then once more without the last action, and that time it has to fail. Now you know that the test notices something.

## 8. Try plain English, with the local models

Two small models read free wording, on your Mac. Get them once (3.6 GB, [details](install.md#local-models-optional)):

```bash
understudy setup --models
```

| Model | Its job | Right, on [19 targets](../benchmarks.md#picking-the-right-element) | Time |
|---|---|---|---|
| Qwen3-VL-2B | Picks the element from a list | 17 | 0.4 s |
| MAI-UI-2B | Points at it on the screenshot | 19 | 1.2 s |

They are asked only when memory and wording don't settle a step, and once a step has passed, it is replayed without them.

[`playbooks/wdio-models/login-natural.feature.md`](../../playbooks/wdio-models/login-natural.feature.md) is the same
flow written freely ("I submit the login form").

```bash
understudy run playbooks/wdio-models/login-natural.feature.md --policy local
```

From the acceptance run, with the memory of this playbook cleared first:

| Run | Result | Model calls | Memory hits | Time |
|---|---|---|---|---|
| First | passed, 8 of 8 | 6 | 0 | 18.8 s |
| Replay, with `--expect-zero-model-calls` | passed, 8 of 8 | 0 | 7 | 9.5 s |

The free-form check ("a confirmation saying the login succeeded is shown") is judged by a model the first time and
replays without one while the screen content is identical (see [decision memory](running.md#decision-memory)). One
earlier run of this playbook failed because the judge was not convinced. Write checks as `I should see "…"` when you
want them exact.

## 9. Let your agent do it

In your own project: `understudy setup --app <your app>`, start your agent, and ask for a change. [Let your agent prove its work](verify-with-your-agent.md)

## Other demo flows

The forms playbook, verbatim from the acceptance run (`--policy local`):

```
Run 20261220-062030-wdio-forms on iPhone-17 (ios 27.3)
  [warn] `reset` restarts the app but keeps its stored data; set UNDERSTUDY_APP_UNDER_TEST to the .app to reinstall it

Scenario: Type in the input and validate the text
  [info] launched org.wdiodemoapp in 4146 ms
✓ 01 L0h  Given the app is launched  39 ms
✓ 02 L0h  And I tap the "Forms" tab  550 ms
✓ 03 L0h  Then I should see "Form components"  0 ms
✓ 04 L0h  When I enter "Hello, this is a demo app" into the "text-input" field  724 ms
✓ 05 L0h  Then I should see "Hello, this is a demo app"  1 ms

Scenario: Turn the switch on and off
  [info] launched org.wdiodemoapp in 4005 ms
✓ 06 L0h  Given the app is launched  39 ms
✓ 07 L0h  And I tap the "Forms" tab  516 ms
✓ 08 L0h  Then I should see "Form components"  0 ms
✓ 09 L0h  Then I should see "Click to turn the switch ON"  0 ms
✓ 10 L0h  When I tap "switch"  723 ms
✓ 11 L0h  Then I should see "Click to turn the switch OFF"  0 ms
✓ 12 L0   When I tap "switch"  412 ms
✓ 13 L0h  Then I should see "Click to turn the switch ON"  0 ms

PASSED  Forms: 2/2 scenarios passed in 11.9 s
model calls: 0, memory hits: 1
```

`signup.feature.md`, `forms-buttons.feature.md` and `long-journey.feature.md` work the same way.

## Android

The demo playbooks also name the Android package (`com.wdiodemoapp`). You need `adb` and an emulator
([Install](install.md#android-optional)). These commands use an emulator called `Pixel_Bench_37`; use the name of
yours (`emulator -list-avds`).

```bash
WITH_ANDROID=1 scripts/fetch-subjects.sh          # adds vendor/apps/wdio-android.apk

SDK=~/Library/Android/sdk
$SDK/emulator/emulator -avd Pixel_Bench_37 &      # wait for it to finish booting
understudy devices --booted                       # shows the serial, for example emulator-5554
$SDK/platform-tools/adb -s emulator-5554 install -r vendor/apps/wdio-android.apk

understudy run playbooks/wdio/login.feature.md --platform android --device emulator-5554 --policy offline
understudy run playbooks/wdio/login.feature.md --platform android --device emulator-5554 --policy offline --expect-zero-model-calls
```

With the emulator running, `devices --booted` prints a line like this next to any booted simulator:

```
emulator-5554  booted    android 17  Pixel_Bench_37
```

**Pass `--platform android`.** The demo playbooks list `ios` first, so without it they run on iOS.

The login takes about 7 seconds with the [companion](install.md#what-gets-installed-on-the-device-the-companion) on the emulator, and about 30 without it.
`long-journey` and `wdio-specs/app.forms` are for iOS only: they use a picker wheel, which is a dialog on Android.

### Pop-ups, deep links and prerequisites on Android

- Android's permission dialog ("Allow … to take pictures and record video?") and an app's own alert are handled by the playbook's
  `interruptions` rules exactly as on iOS: name them by a part of their text, or use `accept`/`dismiss`/`fail`. A prompt that no rule
  names fails the step with `unexpectedScreen`; a prompt left open by an earlier run is answered before the next one starts
  (or the run stops with an `infrastructure` error saying so). Examples: `playbooks/wdio-android/`.
- A deep link is a VIEW intent. `playbooks/wdio/.suite/prerequisites.yaml` gets the demo app to its login form on both platforms with
  `requires: ["app.tab == login"]` (`open_url: wdio://login`); the plan is printed before the first step.
- The App Map and proposals work on Android: `understudy map show --project <dir>`; a step that now works only in another way than the
  remembered one files a proposal and `run --ci` exits 3.

### Limits

- Emulator only so far. Physical devices, rotated screens and devices with several displays are untested.
- Without the [companion](install.md#what-gets-installed-on-the-device-the-companion), only ASCII text can be typed. Other text fails with a clear message.
- Only one tool at a time can read an Android screen. Stop other UI automation (Appium, agent tools) first.
- A very fast swipe just after the demo app's Swipe screen opened was ignored in 3 of 4 tries.
