# Install

One command to install, one to set up your project. No administrator, no macOS permission and no window.

## Requirements

| | Needed |
|---|---|
| Mac | Apple silicon. Tested only on an M1 Pro with 16 GB. |
| macOS | 27.3 is what is tested. The build runs on 15.0 or later, but nothing older than 27.3 has been tried. |
| For iOS apps | Xcode with an iOS simulator. Tested with Xcode 27.3 and iOS 27.3. |
| For Android apps | The Android SDK with `adb` and an emulator ([Android](#android-optional)) |
| For exploring and importing | A coding agent: Claude Code or Codex |
| For local models | Optional: about 8.5 GB of disk and [`uv`](https://docs.astral.sh/uv/) or Python 3.12 |

## Install the program

```bash
curl -fsSL https://github.com/mohamedsalahnassar/understudy/releases/download/v0.1.0-beta.1/install.sh | sh
```

It checks the download against its checksum, puts the program into `~/.local/share/understudy/<version>` and the command into
`~/.local/bin/understudy`. Nothing else is touched. To update, run the command of the newer [release](https://github.com/mohamedsalahnassar/understudy/releases). To remove it, delete those two;
what the program keeps for itself is in `~/Library/Application Support/Understudy`.

From an archive you already have: unpack it with `tar -xzf` in the terminal and run its `install.sh`.

## Set up your project

In your project's folder, with a simulator or emulator running:

```bash
understudy setup --app path/to/YourApp.app
```

`--app` is the build to test: a simulator `.app` or an `.apk`. On iOS it is what makes a clean start clean.

| Setup does | Where |
|---|---|
| Checks Xcode, the simulators and the Android SDK | |
| Builds the iOS test helper for your Xcode, once, about half a minute | `~/Library/Application Support/Understudy/ios-reader` |
| Has macOS prepare its text recognition, up to a minute the first time | |
| Copies the skills into the project | `.claude/skills/` (Claude Code), `.agents/skills/` (Codex) |
| Adds the tools to your agent | `.mcp.json` (Claude Code), `.codex/config.toml` (Codex) |
| Asks whether the agent may look at your app's screens to find test cases | What is on them then goes to the agent's model |

It keeps what else is in those files, and leaves a skill folder alone that it didn't make. Run it again after an update of the
program or of Xcode. `--no-explore` takes the permission to explore back; `--files-only` skips the checks of the Mac.

Then start your agent in that folder and type what setup tells you, for example *"Explore com.example.app on iOS and propose
tests"*. [What happens then](explore-with-an-agent.md).

## What it puts on the simulator

A small helper of its own, built by your Xcode from the sources in the installation, runs next to your app as an XCTest session. It
reads the screen and does the taps and the typing. It listens on this Mac only (`127.0.0.1`), with a token made new for each start.
During a run the simulator's hardware keyboard is switched on, so that the on-screen keyboard doesn't cover your app; afterwards it is
off again. Your app is not changed.

## Android (optional)

Install the Android SDK platform tools and an emulator, for example with Android Studio, and create an AVD (a virtual
device). `adb` is looked for in `ANDROID_HOME`, `ANDROID_SDK_ROOT`, `~/Library/Android/sdk`, then Homebrew. Without it
everything else works and Android devices are simply not listed.

Tried: one emulator (Android 17). **No physical Android device has been tried.**

### What gets installed on the device (the companion)

With `adb` present, the first run on an Android emulator installs a small helper app, the **companion**
(package `io.github.mohamedsalahnassar.understudy.companion`, "Understudy companion" in Settings), and turns on its accessibility service. It
reads the screen and performs taps and text entry in milliseconds instead of the 2 s a `uiautomator dump` takes: a nine-step login drops from about
30 s to about 7 s. It talks to the Mac only through `adb forward` (an abstract local socket; no network permission, nothing leaves the
device), never sends the text of a password field, and needs no other permission. `understudy doctor` reports it
(`Android companion  emulator-5554: ready, version 1`).

- **Where the APK comes from:** it is part of the installation, or `companion/android/build/companion.apk` of a checkout, or the path in `UNDERSTUDY_COMPANION_APK`.
  Without an APK everything works as before, on `uiautomator`.
- **A physical phone** gets the companion only when you name it with `--device <serial>`; a run never picks a phone by itself.
- **Turn it off for a run:** `UNDERSTUDY_ANDROID_COMPANION=off`.
  If the companion does not answer, the run silently uses `uiautomator` and `input`.
- **Remove it:** `adb shell settings put secure enabled_accessibility_services ""` (only if no other accessibility service is in use), then
  `adb uninstall io.github.mohamedsalahnassar.understudy.companion` and `adb forward --remove-all`. The next run installs it again unless it is turned off as above.

## Local model runtime (optional)

Skip this if you only use `--policy offline`. It is what the default policy, `local`, needs. Run:

```bash
understudy setup --models
```

It installs into `~/Library/Application Support/Understudy/`:

| What | Where | Size |
|---|---|---|
| Python 3.12 environment with the packages in `sidecar/requirements.txt` | `venv/` | 0.8 GB |
| Qwen3-VL-2B 4-bit (reads the element list, judges) | the Hugging Face cache, `~/.cache/huggingface` | 1.7 GB |
| MAI-UI-2B (finds targets on screenshots), converted here to 4-bit | `models/MAI-UI-2B-4bit/` | 1.7 GB |

The conversion downloads the original MAI-UI-2B (about 4 GB) into the Hugging Face cache. It is not needed
afterwards; to free the space:

```bash
"$HOME/Library/Application Support/Understudy/venv/bin/hf" cache rm model/Tongyi-MAI/MAI-UI-2B   # asks first
```

The script is safe to run again: it keeps what is already there and never deletes or replaces an environment or a
model. If it reports one as broken or incomplete, move that folder away and run it again.
`UNDERSTUDY_SUPPORT_DIR=<folder>` installs somewhere else, to try the script; the program always reads the default folder.

**A first-time download on a clean Mac has not been tried yet.** The [models have licences of their own](models.md#licences).

The model server never downloads anything by itself (it runs with the Hugging Face hub offline), so run this first.

## ChatGPT / Codex sign-in (optional)

```bash
codex login            # sign in with your ChatGPT account
codex login status
```

This enables the `frontier` and `auto` policies. **They send screen contents to OpenAI** (and, if the `claude` CLI is installed, screenshots of judged checks to Anthropic); read
[what each policy sends](running.md#model-policies-and-what-leaves-the-mac) first. Calls count against your ChatGPT
plan's limits.

## Check your setup

```bash
understudy doctor
```

| Mark | Meaning |
|---|---|
| `✓` | Fine |
| `!` | A warning: something optional is missing, or one of the two platforms |
| `✗` | Runs can't work until you fix this |

It ends with one line each for iOS and Android. One of them has to be ready; if neither is, `doctor` exits 1.

| Line | Fix when it is not `✓` |
|---|---|
| Xcode | Install Xcode, open it once, and select it (`xcode-select`) |
| Simulator | Start one: `xcrun simctl boot "<name>"`, or from Xcode |
| iOS test helper | Run `understudy setup` |
| Android adb, Android device | Only for Android apps: install the SDK, or start an emulator |
| Model runtime, Tree model, Vision model | Only for the `local` policy: `understudy setup --models` |
| Codex CLI | Only for the `frontier` policy |

## Build from source

```bash
git clone https://github.com/mohamedsalahnassar/understudy && cd understudy
swift build -c release                 # .build/release/understudy
companion/android/build.sh             # optional: the Android companion
```

[CONTRIBUTING](../../.github/CONTRIBUTING.md) has the rest.
