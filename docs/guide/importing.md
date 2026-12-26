# Importing existing suites

## What is supported

| Your tests | Today |
|---|---|
| Cucumber / Gherkin features with JS/TS step definitions | `understudy import cucumber`, then an agent rewrites the draft |
| Plain `.feature` files | `understudy convert` (runs as-is, though abstract steps need a model) |
| WebdriverIO / Appium specs (mocha, TypeScript or JavaScript) | `understudy import wdio`, then an agent finishes the draft |
| Maestro flows | `understudy import maestro`, then the same |
| XCUITest classes (Swift) | `understudy import xcuitest`, then the same |
| Espresso / Compose, Detox | No command yet. A coding agent writes playbooks by hand, guided by the importer skill. |

## 1. Draft

### From Cucumber

```bash
understudy import cucumber vendor/appium-boilerplate/tests/features/login.feature \
  --steps vendor/appium-boilerplate/tests/steps -o drafts/ --ios org.wdiodemoapp
```

```
wrote …/drafts/login.feature.md
wrote …/drafts/login.coverage.json
steps with a matching definition: 4/4
warning: tests/steps/login_and_signup_steps.ts:12: a literal credential was masked; put it in front-matter `data` as a secret: ref
```

Options: `--steps <folder>`, `-o <folder>` (default: current folder), `--ios <bundle id>`, `--android <package>`.
Give at least `--ios` or `--android`, or the draft fails `validate` for a missing `app`.

The draft keeps your feature **word for word** and adds notes listing, per step, the definition that handles it, the
selectors its page objects use, its literals and its code. It is not ready to run: a step such as "I enter valid
login credentials" still has to be rewritten.

`login.coverage.json` records, per step, whether a definition matched, where it is, and which selectors it used.

### From specs, flows and XCUITest classes

```bash
understudy import wdio tests/specs -o drafts/ --ios com.example.app --app-source app/src
understudy import maestro .maestro -o drafts/ --platform android --env USERNAME=jo
understudy import xcuitest AppUITests -o drafts/ --ios com.example.app
```

Give the folder of the whole suite, so that helpers, page objects and sub-flows are found. You get one draft per spec,
flow or class, plus `import-coverage.json` and `IMPORT_REPORT.md`, which lists every source step with the playbook
steps written for it or the reason there are none.

| Option | Formats | Meaning |
|---|---|---|
| `-o <folder>` | all | where to write (default: current folder); existing files are kept unless you add `--force` |
| `--ios`, `--android` | all | app ids for the front-matter |
| `--platform ios\|android` | all | which branch to follow where the tests differ by platform |
| `--app-source <folder>` | wdio | React Native source; a button's test id becomes the text it shows |
| `--env name=value` | maestro | a variable of the flows; repeat it for more |
| `--sources <file or folder>` | xcuitest | more Swift code the tests use, such as a file of identifiers; repeat it for more |

Each source step ends up as one of:

- **converted**: written as steps that run without a model;
- **partial**: steps were written, and a TODO says what is missing (for example a wait longer than a check does);
- **left to the runtime**: nothing to write, such as closing the keyboard or a short wait;
- **unsupported**: only a TODO.

A TODO is a comment in the draft, `# TODO(import): …`, and the scenario gets the tag `@import-todo`. **A draft with
TODOs is not a finished test**: the runner ignores comments, so it can pass while checking less than the original.
`run` warns about it in the output and in every report, and `run --strict` refuses it with exit code 2.
Remove the notes and the tag when the draft is finished.
A scenario that lost all its checks fails `validate` on purpose.

Text typed into password fields becomes a `secret:` reference and is masked in the report. Other literals are copied
as they are, so look for tokens and personal data before you commit a draft.

How much converts depends on the suite. Measured on 2026-12-20, as a share of source steps:

| Suite | Converted | Partial | Runtime | Unsupported |
|---|---|---|---|---|
| WebdriverIO demo app specs | 56% | 4% | 11% | 29% |
| Bluesky, Maestro (iOS) | 72% | 8% | 9% | 11% |
| DuckDuckGo Android, Maestro | 40% | 8% | 1% | 52% |
| Sauce Labs demo app, XCUITest | 58% | 1% | 29% | 13% |
| Wikipedia iOS, XCUITest | 3% | 76% | 7% | 14% |

"Converted" means a step was written, not that it was run: of these, only two of the demo app's specs were finished by
hand and run ([playbooks/wdio-specs](../../playbooks/wdio-specs/IMPORT_REPORT.md)). Most gaps are steps that run only
under a condition, scripts, launch settings and elements picked by position.

## 2. Let a coding agent finish it

The [importer skill](../../skills/understudy-import/SKILL.md) is a folder of instructions for coding agents such as Claude
Code or Codex. It rewrites abstract steps into concrete ones, keeps the original as a comment, turns credentials into
`secret:` refs and writes `IMPORT_REPORT.md`. It tells the agent never to weaken an expectation.

**Claude Code**: copy the skill into your project, then ask for the migration.

```bash
mkdir -p .claude/skills && cp -R <understudy-repo>/skills/understudy-import .claude/skills/
```

> "Use the importer skill to convert the tests in `tests/features` into playbooks."

**Codex or another agent**: point it at the file.

> "Read `<understudy-repo>/skills/understudy-import/SKILL.md` and follow it to convert the tests in `tests/features`."

The copy command was run; loading the skill in either tool was not tested for this page. The agent sends your test
code to its own model provider, under your agreement with them.

## 3. Check the coverage report

Read `IMPORT_REPORT.md` before trusting the result. It has one row per original step or test, marked `full`,
`partial` or `not expressed`, and lists anything added, weakened or dropped.
[The demo suite's report](../../playbooks/wdio/IMPORT_REPORT.md) is a real example: one check is weaker than the
original (the form echo) and the picker-wheel test is not expressed there.

## 4. Verify by running

```bash
understudy validate playbooks/*.feature.md
understudy run playbooks/login.feature.md --policy offline
```

Run the original suite and the playbooks against the same build and compare verdicts. If a step fails, decide
whether the playbook or the app is wrong. Never change an expected result just to pass.
