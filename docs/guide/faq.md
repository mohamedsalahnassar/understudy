# FAQ

**What does it cost?** Nothing. It is [MIT-licensed](../../LICENSE): use it, change it and ship it, at work or at home, with every feature included.
If you use a cloud model or a coding agent, that provider's plan applies.

**Is it ready for production?** It is a beta. It has been used on one Mac, on simulators and emulators. Commands and file formats may still
change; [CHANGELOG](../../CHANGELOG.md) says when they do. Run it beside the tests you trust today.

**Do I need an internet connection or a ChatGPT account?** Not for `offline` or `local` runs once everything is
installed. ChatGPT is only used by `frontier` and `auto`.

**Is anything sent to the authors?** No. There is no telemetry, no account and no update check. See [what each policy
sends](running.md#model-policies-and-what-leaves-the-mac).

**Can it test an Android app?** Yes, on an emulator, with `adb` installed ([Quickstart](quickstart.md#android)). The
demo app's login, sign-up and forms flows pass without a model. No physical Android device has been tried.

**Can it test a physical iPhone?** Not yet; it is on the [roadmap](../ROADMAP.md).

**Why is my Android run slow?** Probably the [companion](install.md#what-gets-installed-on-the-device-the-companion) is not running. With it the demo
login takes about 7 s; without it, reading the screen takes about 2 s each time and the login about 30 s. `understudy doctor` shows its state.

**Can it test my app if I did not write it for testing?** It needs a simulator build (`.app`) or an Android package
(`.apk`), and depends on what the app exposes to accessibility. It has been tried on open-source apps of many kinds,
[with mixed results](../benchmarks.md#exploring-apps-it-had-never-seen). Games and custom-drawn
views rely on the vision model.

**Does a passing replay mean the app is unchanged?** No. It means the recorded targets were found and every
assertion held on the live screen (a judge-approved claim: that the screen's readable content was identical).

**Will it silently "fix" a broken test?** Assertions are never healed. For actions, a step whose
remembered target is gone is resolved again. If that leads to another control, the step is marked pending review and memory keeps
the old way until you accept the proposal. See [When the app changes](app-changes.md).

**Can I run it while I use my Mac?** Yes. Runs work inside the simulator or emulator, never move your pointer and don't need its window.
Quitting Apple's Device Hub also shuts down the simulators it started, which ends a run; the next run starts the simulator again without a window.
They do take processor time.

**Does it need macOS permissions or an administrator?** No.

**Do I need an app window?** No. You talk to your coding agent, or use the command line; you review on a page in your browser.

**Can several tests run at once?** Yes, on several simulators or emulators, and over several Macs: [`--parallel` and `--shard`](running.md#several-at-the-same-time).

**Can I use it while an agent works on my app?** That is what it is best at: [Let your agent prove its work](verify-with-your-agent.md).

**Does it replace Appium or XCUITest?** For many journeys on a simulator it can; for real phones, no. [The comparison](../comparison.md) says when to take which. Try it beside your suite and compare verdicts.
