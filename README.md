<p align="center">
  <img src="docs/assets/hero.svg" width="100%" alt="Understudy. Your agent changed it. Now see it proven. Understudy runs your mobile app on a simulator or emulator, step by step, and your coding agent keeps the tests true to the app. Free and open source.">
</p>

<p align="center">
  <a href="https://github.com/mohamedsalahnassar/understudy/actions/workflows/ci.yml"><img src="https://github.com/mohamedsalahnassar/understudy/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="https://github.com/mohamedsalahnassar/understudy/releases"><img src="https://img.shields.io/github/v/release/mohamedsalahnassar/understudy?include_prereleases&sort=semver&filter=v*&label=release&color=257de0" alt="Release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/licence-MIT-257de0" alt="MIT licence"></a>
  <img src="https://img.shields.io/badge/runs%20on-macOS%20·%20Apple%20silicon-5a6072" alt="Runs on macOS with Apple silicon">
</p>

<p align="center">
  <a href="#try-it"><b>Try it</b></a> ·
  <a href="docs/comparison.md"><b>Compare</b></a> ·
  <a href="docs/README.md"><b>Documentation</b></a> ·
  <a href="docs/benchmarks.md"><b>Benchmarks</b></a> ·
  <a href="docs/ROADMAP.md"><b>Roadmap</b></a> ·
  <a href="https://github.com/mohamedsalahnassar/understudy/discussions"><b>Discussions</b></a>
</p>

**Your coding agent can build a feature in minutes. Who checks that it works?** Understudy lets the agent do that too: it runs your app on a real iOS simulator or Android emulator, taps through it like a
person, and shows you a picture of every step. The agent also keeps the tests in step with the app: it adds, changes and removes them as the app changes, and tells you about every check it touched.

A test is a page of plain language in git. The first run works out how to do each step; after that it is played back from memory: no AI model, no bill, the same path every time.
Free, open source, and on your own Mac.

<p align="center">
  <img src="docs/assets/demo.webp" width="100%" alt="A real run: the terminal prints each step of a login test as it passes, while the app on the iOS simulator follows.">
  <br><sub>A real run on an iOS simulator, replayed from memory. Not sped up; the start of the app is cut.</sub>
</p>

## Verification is the work now

> Verification is the slowest step in most agent work, because it's the step that usually waits on a human. Make the agent able to do it, and you stop being the bottleneck.
>
> — Lauren Tan, in the guide of [pstack](https://github.com/cursor/plugins/blob/main/pstack/docs/guide/06-verify-and-ship.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/loop-dark.svg">
  <img src="docs/assets/loop-light.svg" width="100%" alt="Your coding agent changes the app. understudy affected finds the tests it touches and what has none. understudy run does each step on a simulator or emulator. The agent amends, adds or deletes tests to match the app. understudy prove passes each new test twice, and makes sure it fails without its last action. If a test fails and nobody asked for that, the app is fixed, never the test. You get a report with every check that was changed.">
</picture>

- **It finds its own tests.** [`affected`](docs/guide/verify-with-your-agent.md#affected-finds-more-if-you-tell-it-more) reads the code change and lists the tests it may break, and the files no test answers for.
- **It proves them.** A test that can't fail is worthless. [`prove`](docs/guide/verify-with-your-agent.md#why-you-can-believe-it) runs each one again without its last action, and it has to fail.
- **It can't quietly move the goalposts.** The program judges, not the agent, and every check that was changed is printed for you.

[Let your agent prove its work](docs/guide/verify-with-your-agent.md) has the whole set-up.

## Try it

You need a Mac with Apple silicon, and Xcode or the Android SDK. Start a simulator or emulator. Then, in your app's folder:

```bash
curl -fsSL https://github.com/mohamedsalahnassar/understudy/releases/download/v0.1.0-beta.2/install.sh | sh
understudy setup --app path/to/YourApp.app        # or an .apk
```

Start Claude Code or Codex in the same folder. **No tests yet?**

> Explore com.example.app on iOS and propose tests

Your browser opens with what the agent found. Approve what you like, and it writes those tests. **Then just work:**

> Rename Checkout to Place order, and allow at most five of a product

The agent changes the app, runs the tests the change touches, updates them, adds the new case, and reports.

No account, no administrator, no macOS permission. **No app at hand, or no coding agent?** The [Quickstart](docs/guide/quickstart.md) uses an open-source demo app and needs neither.
**Have tests in** Cucumber, WebdriverIO, Appium, Maestro or XCUITest? [Import them](docs/guide/importing.md).

## A test

```markdown
---
id: checkout
app: { ios: com.example.app, android: com.example.app }
data: { email: sam@example.com, password: "secret:test-password" }
stubs: { routes: [{ on: "POST /orders", status: 503, times: 1 }, { on: "POST /orders", status: 201 }] }
launch: { args: [-api, "{{stubs.url}}"] }
assertions: { saved: { tool: app.database, args: { file: Documents/shop.sqlite, query: "select * from orders" }, expect: { "$.count": 1 } } }
---
# Feature: Checkout

## Scenario: The server fails once, and the order still arrives

* Given the app is launched
* When I enter "${email}" into the "Email" field
* And I enter "${password}" into the "Password" field
* And I tap "Log in"
* And if I see "Allow notifications", I tap "Not now"
* And I tap "Add to cart" 3 times
* And I tap "Place order" until I see "Order confirmed", at most 3 times
* Then I should see "Total: $36.00"
* And the order was saved once [saved]
```

Most tests need only the header's first two lines and the steps. [Writing playbooks](docs/guide/playbooks.md) has the rest.

## What happens inside

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/step-dark.svg">
  <img src="docs/assets/step-light.svg" width="100%" alt="How a playbook is carried out. The file is read and checked. For each step the program finds the target on the live screen: by memory, by the wording, by a small model on the list of elements, by a small model on the picture, or, only if you allow it, by a cloud model. The guard refuses what is forbidden, the step is done, the screen settles, a picture is kept and the way is remembered. Checks look at the live screen or inside the app, and are never bent.">
</picture>

[Architecture](docs/development/architecture.md) shows the parts of the program and how they work together.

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

## Is it better than the usual way of testing?

| Usual way | The trouble with it | With Understudy |
|---|---|---|
| **By hand** before each release | Slow and dull, so it gets skipped or done differently each time | Described once, then repeated the same way as often as you like, with a picture of every step |
| **UI tests in code** (XCUITest, Espresso) | Somebody writes and maintains code, once for each platform. A renamed button breaks the test | Plain sentences, one file for iOS and Android if both use the same words. A renamed button is usually found again, and waits for your yes |
| **Cucumber with WebdriverIO and Appium** | Behind every sentence there is a step definition, a page object and two selectors to look after | Nothing behind the sentence. The program finds the button by what a person sees |
| **An AI agent that tests every time** | Each run costs tokens, may go another way, and the agent judges itself | The model is needed to learn a step, not to repeat it: 6 model calls the first time, 0 after that ([measured](docs/benchmarks.md#a-login-first-time-and-from-memory)) |

[**The full comparison**](docs/comparison.md), with code side by side: XCUITest, Espresso, Appium, Maestro, Detox and Android Studio's Journeys, and when to choose which.

**Which used to be reasons for code**, and no longer are:

| | |
|---|---|
| **Fake a server answer** | A [stub server](docs/guide/playbooks.md#a-server-that-does-what-you-say) is built in: errors, delays, empty lists, for the calls you name |
| **Loops and conditions** | `3 times`, `until I see …`, `if I see …` |
| **Look inside the app** | Checks on its [database, files, settings and server calls](docs/guide/playbooks.md#a-look-inside-the-app), and on your backend |
| **Being sure of a new test** | `prove`, and every step's picture |
| **Many tests at once** | `--parallel` on several simulators, `--shard` over several Macs. Six tests took 45 s on two simulators, 73 s on one |

**Stay with what you have** when you must test on real phones (that comes next), when your app is a game or draws its own controls, or when a unit test can check the same thing: that is always faster.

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

An agent explored open-source apps it had never seen. All 31 passing tests it wrote passed again every time they were repeated, 62 of 62 runs, without a model.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/assets/journeys-dark.svg">
  <img src="docs/assets/journeys-light.svg" width="760" alt="Six journeys asked for in each of five unseen apps that open without an account: 22 of 30 got a passing test. Android: 6, 6 and 5 of 6. iOS: 3 and 2 of 6.">
</picture>

**The two small models** that read free wording run on your Mac, and [install with one command](docs/guide/install.md#local-models-optional):

| | Finds the right element | Time |
|---|---|---|
| Qwen3-VL-2B, from the list of elements | 17 of 19 | 0.4 s |
| MAI-UI-2B, from the screenshot | 19 of 19 | 1.2 s |

**It is a beta.** Simulators and emulators for now, tried on one Mac with macOS 27.3 and Xcode 27.3. Commands may still change. [What comes next](docs/ROADMAP.md)

## More it can do

- **Five [skills](skills) for coding agents**, and an [MCP server](docs/guide/mcp.md): verify a change, explore an app, import tests, run and explain them, and know the whole tool.
- **Check the backend too.** After the app says "Order placed", ask your API [whether it really was](docs/guide/backend-checks.md).
- **Start where the test starts.** Sign in or fill the cart [through your API](docs/guide/prerequisites.md) instead of through the screen.
- **Work in CI.** [`understudy run --ci`](docs/guide/ci.md) with clear exit codes and merged reports.
- **Show your work.** [Signed evidence, an audit log, locked policies and roles](docs/guide/organisations.md) for teams that must prove what was tested.

All of it is in the one free version.

## Join in

Understudy is young, and has seen few apps. **The most helpful thing you can do is try it on yours and [say what happened](https://github.com/mohamedsalahnassar/understudy/discussions).**

- [Report a bug](https://github.com/mohamedsalahnassar/understudy/issues/new/choose), above all a test that passed or failed wrongly
- [Contribute](.github/CONTRIBUTING.md): how to build, test and send a change
- [Get help](.github/SUPPORT.md) · [Report a security problem](.github/SECURITY.md) · [Code of conduct](.github/CODE_OF_CONDUCT.md)

## Licence

[MIT](LICENSE). Use it for anything, at work or at home. [Third-party software](docs/THIRD_PARTY.md) has its own licences.
