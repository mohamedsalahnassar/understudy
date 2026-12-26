<p align="center">
  <img src="docs/assets/hero.svg" width="100%" alt="Understudy. Your UI tests, learned by heart. Your coding agent explores the app and proposes tests. You approve them. Your Mac repeats them on iOS and Android, without an AI model.">
</p>

<p align="center">
  <a href="https://github.com/mohamedsalahnassar/understudy/actions/workflows/ci.yml"><img src="https://github.com/mohamedsalahnassar/understudy/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/mohamedsalahnassar/understudy/releases"><img src="https://img.shields.io/github/v/release/mohamedsalahnassar/understudy?include_prereleases&label=release&color=257de0" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/licence-MIT-257de0" alt="MIT licence"></a>
  <img src="https://img.shields.io/badge/runs%20on-macOS%20·%20Apple%20silicon-5a6072" alt="Runs on macOS with Apple silicon">
</p>

<p align="center">
  <a href="#try-it"><b>Try it</b></a> ·
  <a href="#is-it-better-than-the-usual-way-of-testing"><b>Is it for me?</b></a> ·
  <a href="docs/README.md"><b>Documentation</b></a> ·
  <a href="docs/benchmarks.md"><b>Benchmarks</b></a> ·
  <a href="docs/ROADMAP.md"><b>Roadmap</b></a> ·
  <a href="https://github.com/mohamedsalahnassar/understudy/discussions"><b>Discussions</b></a>
</p>

**Understudy tests mobile apps the way a person would: it looks at the screen, taps and types.** A test is a page of plain language that you keep in git. The first run
works out how to do each step. From then on it is played back from memory: no AI model, no bill, the same path every time.

It is free, open source, and runs on your own Mac.

<p align="center">
  <img src="docs/assets/demo.webp" width="100%" alt="A real run: the terminal prints each step of a login test as it passes, while the app on the iOS simulator follows.">
  <br><sub>A real run on an iOS simulator, replayed from memory. Not sped up; the start of the app is cut.</sub>
</p>

## How it works

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/how-dark.svg">
  <img src="docs/assets/how-light.svg" width="100%" alt="Explore: your coding agent uses the app and proposes test cases. Review: you approve, change or reject them on a page. Write: your agent writes the approved ones as Markdown. Repeat: your Mac runs them from memory, with no AI model.">
</picture>
</p>

**Have tests already, or a flow in mind?** [Import tests](docs/guide/importing.md) from Cucumber, WebdriverIO, Appium, Maestro or XCUITest, or [write one yourself](docs/guide/playbooks.md):

```markdown
---
id: login
app: { ios: com.example.app, android: com.example.app }
data: { email: sam@example.com, password: "secret:test-password" }
---
# Feature: Login

## Scenario: Successful login

* Given the app is launched
* When I enter "${email}" into the "Email" field
* And I enter "${password}" into the "Password" field
* And I tap "Log in"
* Then I should see "Welcome back"
```

## Is it better than the usual way of testing?

For some things, yes. For others, no. Here is both.

**What you gain**

| Usual way | The trouble with it | With Understudy |
|---|---|---|
| **By hand** before each release | Slow and dull, so it gets skipped or done differently each time | Described once, then repeated the same way as often as you like, with a picture of every step |
| **UI tests in code** (XCUITest, Espresso, Appium) | Someone has to write and maintain code and selectors, often once per platform | Plain sentences that anyone on the team can read. One file can cover iOS and Android if both apps use the same words |
| | A renamed or moved button breaks the test | It usually finds the button again, and asks you before it accepts the change |
| | You start from an empty file | Your coding agent uses the app and proposes the first tests |
| **An AI agent that tests every time** | Each run costs tokens and may go another way | The model is needed to learn a step, not to repeat it: 6 model calls the first time, 0 after that ([measured](docs/benchmarks.md#a-login-first-time-and-from-memory)) |

**What you give up**

- **Control.** Code can fake a server answer, loop, or look inside the app. A playbook sees only the screen, and your API if you connect it.
- **Certainty while learning.** A model can pick the wrong button. Read a new test and its pictures before you trust it. Checks with the expected text in quotes don't use a model.
- **Parallel runs.** One test at a time on each Mac, so a big suite takes long.
- **Real phones and a long track record.** Neither is there yet.

**What it doesn't change.** Any test through the screen is slower and breaks more easily than a unit test. Keep your unit tests, and use this for the few journeys that must never break. We haven't
measured whether it is faster than a coded UI test, or how much work it saves over months. We don't claim either.

| Use Understudy when | Stay with what you have when |
|---|---|
| you have few or no UI tests, and know you should | your coded UI tests are stable and somebody looks after them |
| people who don't write code should read or write the tests | you need real devices, or hundreds of tests in parallel |
| you ship the same app on iOS and Android | your app is a game or draws its own controls |
| the app's screens must stay on your Mac (write or import the tests then: exploring shows the screens to your agent) | a unit or API test can check the same thing |

## Try it

You need a Mac with Apple silicon, and Xcode or the Android SDK. Start a simulator or emulator. Then, in your app's folder:

```bash
curl -fsSL https://github.com/mohamedsalahnassar/understudy/releases/download/v0.1.0-beta.1/install.sh | sh
understudy setup --app path/to/YourApp.app        # or an .apk
```

Start Claude Code or Codex in the same folder and type:

> Explore com.example.app on iOS and propose tests

Your browser opens with what the agent found. Approve what you like, and it writes those tests. Run them whenever you want:

```bash
understudy run playbooks/explored/*.feature.md --policy offline
```

No account, no administrator, no macOS permission. **No app at hand, or no coding agent?** The [Quickstart](docs/guide/quickstart.md) uses an open-source demo app and needs neither.

## You stay in charge

The agent proposes; it can't decide. Every case comes with the steps it really took and pictures of the screens. You approve, reword, reject or add your own.

<p align="center">
  <a href="docs/guide/explore-with-an-agent.md"><img src="docs/assets/review.webp" width="100%" alt="The review page: proposed test cases with their steps, the expected result, screenshots, and buttons to approve or reject."></a>
</p>

- **A failed check stays failed.** Understudy never bends a test to make it pass.
- **When a button moves or gets a new name**, it usually finds the button again and [asks you to accept the change](docs/guide/app-changes.md).
- **Forbidden means forbidden.** "Delete account" and whatever you add is [refused by the program](docs/guide/discovery.md#the-action-guard), whatever a model wants.

## See what happened

Every run leaves a report with a picture of each step, how the step was found, and how long it took. Also as JUnit, CTRF, Markdown, Allure, OpenTelemetry and PDF.

<p align="center">
  <a href="docs/guide/reports.md"><img src="docs/assets/report.webp" width="100%" alt="The report of a failed run: the list of steps with their status, and the failed check with a screenshot."></a>
</p>

## What leaves your Mac

Nothing, unless you choose otherwise.

| Mode | Models | Sent out |
|---|---|---|
| `offline` | none | nothing |
| `local` (default) | two small ones, on your Mac | nothing |
| `auto`, `frontier` | ChatGPT or Claude, through your own account | screens of the app |
| Exploring with your coding agent | the agent's | screens of the app |

There is no telemetry. Your app makes its own network calls, as always. [Security and data handling](docs/guide/security.md) has the details.

## How good is it?

Measured on one Mac (M1 Pro, 16 GB). [How, and what it doesn't show](docs/benchmarks.md).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/login-dark.svg">
  <img src="docs/assets/login-light.svg" width="760" alt="One login test. iOS in free wording, first run: 23.4 seconds and 6 model calls. iOS from memory: 11.4 seconds, 0 model calls. Android from memory: 7 seconds, 0 model calls.">
</picture>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/journeys-dark.svg">
  <img src="docs/assets/journeys-light.svg" width="760" alt="Six journeys asked for in each of six unseen apps. Android: 6, 6 and 5 of 6. iOS: 3, 2 and 0 of 6; the last one needs an account that was not given.">
</picture>

Half of the misses were our own faults. They are fixed, but no new apps have been explored since, so the score stays.

**This is a beta. Know before you start:**

- Simulators and emulators only. No physical phone has been tried.
- It has been used on one Mac, with macOS 27.3 and Xcode 27.3.
- Exploring is weaker on iOS than on Android.
- Apps that need an account need a test account from you.
- A control without an accessibility name can't be reached by the explorer. Games and custom-drawn screens are hard.
- One test at a time on each Mac.

## How it compares to other tools

| | Understudy | Appium, XCUITest, Espresso | Maestro | Cloud AI testers |
|---|---|---|---|---|
| A test is | plain language in Markdown | code | YAML | usually plain language |
| Finds elements by | what a person sees; a model if needed | selectors you write | text and ids you write | a model |
| Model needed to repeat a run | no | no | no | often |
| Your app's screens stay with you | yes, by default | yes | yes, when run locally | they go to the vendor |
| Physical devices | not yet | yes | Android | often |
| Maturity | beta | many years | years | varies |

As we understand these tools in December 2026; [corrections](https://github.com/mohamedsalahnassar/understudy/issues) are welcome. If your suite works, keep it. Understudy can run beside it, and [import](docs/guide/importing.md) from it.

## More it can do

- **Check the backend too.** After the app says "Order placed", ask your API [whether it really was](docs/guide/backend-checks.md).
- **Start where the test starts.** Sign in or fill the cart [through your API](docs/guide/prerequisites.md) instead of through the screen.
- **Work in CI.** [`understudy run --ci`](docs/guide/ci.md) with clear exit codes and merged reports.
- **Talk to coding agents.** Three [skills](skills) and an [MCP server](docs/guide/mcp.md) to explore, import, run and explain tests.
- **Show your work.** [Signed evidence, an audit log, locked policies and roles](docs/guide/organisations.md) for teams that must prove what was tested.

All of it is in the one free version.

## Join in

Understudy is young, and has seen few apps. **The most helpful thing you can do is try it on yours and [say what happened](https://github.com/mohamedsalahnassar/understudy/discussions).**

- [Report a bug](https://github.com/mohamedsalahnassar/understudy/issues/new/choose), above all a test that passed or failed wrongly
- [Contribute](.github/CONTRIBUTING.md): how to build, test and send a change
- [Get help](.github/SUPPORT.md) · [Report a security problem](.github/SECURITY.md) · [Code of conduct](.github/CODE_OF_CONDUCT.md)

## Licence

[MIT](LICENSE). Use it for anything, at work or at home. [Third-party software](docs/THIRD_PARTY.md) has its own licences.
