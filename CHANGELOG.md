# Changelog

Follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and [Semantic Versioning](https://semver.org). While the version starts with `0.`, commands and files may still change.

## [Unreleased]

### Added

- `prove` looks at every check, not only the last ones, and names with its line each one that was true already before the steps in front of it. It takes no extra run ([#18](https://github.com/mohamedsalahnassar/understudy/issues/18)).
- When the app crashes, the failed step names the reason, and the crash report is kept next to its picture ([#17](https://github.com/mohamedsalahnassar/understudy/issues/17)).

### Changed

- **`affected` no longer reads as if nothing were at risk** when app code changed and no playbook matches. It says that the risk is unknown and lists the playbooks tagged `@smoke`, or all of them; so does `--paths`. When only part of the change matches, it adds those tagged `@smoke` ([#19](https://github.com/mohamedsalahnassar/understudy/issues/19)).

### Fixed

- **`I should see "Paid"` passed on a screen that says "Not paid".** A text no longer counts as found in its opposite. The same goes for `the "status" field should contain "paid"`. If you mean the negative, write all of it. A test that passed because of this now fails.
- **A check could pass on an identifier that nobody sees**, after the text on the screen had changed. An identifier now counts only if it reads like one (`cart-total`) or its element shows no text.
- `prove` took any failure without the last action as proof, also a pop-up in the way. Now a check has to fail.
- The reason of a passed check names the text it was found in.
- **A check could pass after the app had crashed or closed.** The home screen was read in its place, and `I should not see "X"` holds there. The step now fails as `appStopped`, or as `appNotInFront` when the app still runs behind something else ([#15](https://github.com/mohamedsalahnassar/understudy/issues/15), [#16](https://github.com/mohamedsalahnassar/understudy/issues/16)). On Android this includes an app that the system starts again after the crash.
- An app that crashes while starting is a failed test (exit code 1) soon after. On iOS it was an infrastructure error after more than thirty seconds.

## [0.1.0-beta.2] - 2026-12-26

### Added

- **For coding agents that change an app:** the skill `understudy-verify` runs the tests a change touches and keeps them in step with the app; the skill `understudy` explains the whole tool. Also as a Claude Code plugin.
- `understudy affected`: which playbooks a code change may touch, which files have none, and which checks were changed. `covers:` in a playbook names the code it answers for.
- `understudy prove`: a test has to pass twice without a model, and to fail without its last action.
- Several devices at the same time: `run --parallel <n>`, `--device` more than once, and `--shard <i/n>` for several Macs.
- Steps `… 3 times`, `… until I see "X"` and `if I see "X", …`.
- `stubs:` answers for the app's server: errors, delays, other content, only for the calls you name.
- Checks inside the app: `app.database`, `app.file`, `app.preference`, `app.requests`.
- The local models as one ready-made download from our own release, checked before use.
- [A comparison with other tools](docs/comparison.md), and pictures of what happens inside.
- Tests on a real simulator run on GitHub's Macs every week.

### Fixed

- iOS: a tap on a SwiftUI switch landed on its label and did nothing.
- A prerequisite such as `logged-in` was taken to hold although another playbook had run in between.
- The same when the app forgets it on every restart: it is now made true again instead of failing the test.
- The vision model's checksum was missing from run manifests.
- Two runs at the same time: what one learned about a playbook could be overwritten by the other, and the second one had no local models.

### Security

- The model server opens only PNG and JPEG pictures. (Pillow 13 has a crash in `ImageMath`, CVE-2026-137940, without a fixed version so far. Understudy never used that part.)

## [0.1.0-beta.1] - 2026-12-26

The first public release.

### What is in it

- **Playbooks**: tests in Markdown with Gherkin steps, validated, for iOS simulators and Android emulators.
- **Runs without a model**: common wording is matched directly, and what worked is replayed from memory. Local models and, only if you allow it, cloud models for free wording.
- **Skills and an MCP server for coding agents** (Claude Code, Codex): explore an app and propose tests, import existing tests, run and explain tests.
- **A review page** on which you approve, change or reject what the agent proposes.
- **Importers** for Cucumber, WebdriverIO/Appium, Maestro and XCUITest.
- **Checks that don't bend**: a failed check stays failed; a changed button is found again and waits for your approval.
- **Safety rails**: an action guard in the engine, forbidden controls, no sign-in to live services while exploring.
- **Known starting states and backend checks** through scripts, OpenAPI operations and MCP servers.
- **Reports**: HTML, JUnit, CTRF, Markdown, Allure, OpenTelemetry and PDF. `run --ci` with exit codes for CI.
- **For organisations**: signed policy, egress records, audit log, signed run manifests, roles. All free.

### Known limits

- Simulators and emulators only; tried on one Mac.
- Exploring is weaker on iOS than on Android ([benchmarks](docs/benchmarks.md)).
- One test at a time on each Mac.

[Unreleased]: https://github.com/mohamedsalahnassar/understudy/compare/v0.1.0-beta.2...HEAD
[0.1.0-beta.2]: https://github.com/mohamedsalahnassar/understudy/compare/v0.1.0-beta.1...v0.1.0-beta.2
[0.1.0-beta.1]: https://github.com/mohamedsalahnassar/understudy/releases/tag/v0.1.0-beta.1
