# Changelog

Follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and [Semantic Versioning](https://semver.org). While the version starts with `0.`, commands and files may still change.

## [Unreleased]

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

[Unreleased]: https://github.com/mohamedsalahnassar/understudy/compare/v0.1.0-beta.1...HEAD
[0.1.0-beta.1]: https://github.com/mohamedsalahnassar/understudy/releases/tag/v0.1.0-beta.1
