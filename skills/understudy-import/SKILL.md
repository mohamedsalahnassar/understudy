---
name: understudy-import
description: Convert an existing mobile UI test suite (Cucumber features with step definitions, WebdriverIO/Appium specs and page objects, Maestro flows, XCUITest classes) into intent-level `.feature.md` playbooks that the Understudy runtime can run, mostly without a model. Use when asked to migrate, import or port mobile UI tests into playbooks.
---

# Import a test suite into playbooks

A **playbook** is a `.feature.md` file: YAML front-matter, then Gherkin written in Markdown. The full format is in
[references/PLAYBOOK_FORMAT.md](references/PLAYBOOK_FORMAT.md). The step phrasings that run without a model are in
[references/step-phrasebook.md](references/step-phrasebook.md). **Read both before writing anything.**

Your job is to turn what the old tests *do in code* into what a user *intends*, step by step, without losing or
weakening a single check.

The command below is `understudy`.

## 1. Find the suite

Locate feature files (`*.feature`), step definitions, page or screen objects, spec files (`*.spec.ts`,
`*.e2e.js`, Maestro `*.yaml`, Swift files with `XCTestCase` classes), the app ids (bundle id, Android package) and, if you can, the app's source.

## 2. Draft

For Cucumber features:

```bash
understudy import cucumber path/to/login.feature --steps path/to/steps -o drafts/ \
  --ios com.example.app --android com.example.app
```

You get `drafts/login.feature.md`, the feature copied verbatim with a `## Notes for the agent` section listing,
for each step, the definition that handles it, the selectors its page objects use, its literals and its code;
and `drafts/login.coverage.json`. Read the warnings it prints. Masked credentials (`••••`) are intentional.

For specs, flows and XCUITest classes, give the whole suite folder, so that helpers are found:

```bash
understudy import wdio tests/specs -o drafts/ --ios com.example.app --app-source app/src
understudy import maestro .maestro -o drafts/ --platform android
understudy import xcuitest AppUITests -o drafts/ --ios com.example.app
```

These write one draft per spec, flow or class with **steps already in phrasebook form**, `import-coverage.json`, and a
draft `IMPORT_REPORT.md` with one row per source step. Read [references/import-formats.md](references/import-formats.md)
before working on such a draft: it says what each importer can and cannot follow. In short:

- Every step the importer could not convert is a `# TODO(import): <reason>` line next to its original. Work through
  all of them (step 4 below), then delete the line and the `@import-todo` tag. Never delete a TODO without either
  writing the step or recording the gap in the report.
- A scenario that fails `validate` with "no outcome" lost its checks in the import. Restore them from the source; do
  not silence it with `@action-only`.
- Converted steps were not run. Check names against the app: an id in the source may not reach the device.

For formats without an importer (Espresso, Detox, XPath-heavy suites), write the playbook by hand: one scenario per
test, the set-up that runs before each becomes `## Background:`.

## 3. Read the code behind each step

The draft's notes are a starting point, not the truth. Open the step definitions, the page objects and any helpers
they call. Follow branches (`if (type === 'login')`) using the arguments of *this* step. Confirm every label and
test id in the app source when you have it: in React Native, `testID` becomes the iOS accessibility identifier.

## 4. Rewrite

Replace each abstract step with concrete steps in phrasebook form, and keep the original above its expansion:

```markdown
<!-- Original: When I enter valid login credentials -->
* When I enter "${email}" into the "input-email" field
* And I enter "${password}" into the "input-password" field
* And I tap "LOGIN"
```

Rules:

- One user intent per step. No selectors syntax (`~id`, XPath, predicates): write the id or label in quotes.
- Use an identifier for text fields and switches. For buttons and texts prefer the **visible text**, exactly as
  cased: an identifier in the source may not reach the accessibility tree (React Native views marked
  `accessible={false}`, and many static texts). If a device is available, check the tree before relying on one.
- Drop mechanics the runtime handles itself: explicit waits, `waitForDisplayed`, scroll-into-view, retries.
  Keep a hint in the notes if one mattered (for example "the keyboard can hide the button").
- **Never weaken an expectation.** Every `expect`/`assert` and every "wait until it appears" that checks a result
  becomes a `Then` step. If the original checked an alert contains `Success`, write `I should see "Success"`.
  Do not invent stronger ones silently; if you add one (a screen check after navigating), say so in the report.
- Platform branches (`driver.isIOS`): write the user intent once. If the platforms really differ, write two
  playbooks and set `platforms` accordingly.
- A picker wheel on iOS: with the wheel on screen, `I scroll down` selects its next row and `I scroll up` the one
  before. Count the rows in the app (a placeholder is a row too), tap the button that closes it, then check the value.
- What the phrasebook cannot express (drag and drop, counting, colours): either write it as one clear
  English sentence, which needs a model lane, or leave it out and record it in the report. Never fake it.

## 5. Front-matter

```yaml
---
id: shop-login                # unique in the project: letters, digits, . _ -
title: Login
app:
  ios: com.example.app
  android: com.example.app
tags: [smoke]
data:
  email: qa@example.com
  password: secret:qa-password
source: "tests/features/login.feature@<commit>"
---
```

- Test data goes in `data` and steps refer to it as `${name}`.
- Passwords, tokens and keys are **always** `secret:<name>` refs. The value then comes from the environment or the
  keychain at run time. The only exception is a public demo password published with an open-source sample app:
  write it literally, add a `# FLAGGED` comment above it, and mention it in the report.
- `source` records the upstream file and commit.
- Add `reset: perScenario` if each scenario needs a fresh app.

## 6. Notes for the agent

Replace the draft's per-step dump with a few short facts that help a model when a step does not resolve. Put any
code inside a blockquote (`> ```ts`): a bare code block or a step-like bullet would confuse other Gherkin tools.
Do not put secrets or personal data here.

## 7. Verify

```bash
understudy validate playbooks/**/*.feature.md
```

Fix every message. If a device is available:

```bash
understudy run playbooks/login.feature.md --policy offline   # phrasebook steps only, no model
understudy run playbooks/login.feature.md --policy local     # local models may resolve the rest
```

If a step fails, work out whether the playbook or the app is wrong. Fix wrong targets. **Never change an expected
result to make a run pass**: report it instead.

## 8. Report

Write `IMPORT_REPORT.md` beside the playbooks (replace the drafted one, which describes the draft, not your result):

- the source repository, commit and files read;
- a table with one row per upstream step (or per `it` block): original, playbook steps, status
  (`full`, `partial`, `not expressed`) and why;
- assertions added, weakened or dropped (there should be none weakened or dropped without a reason);
- secrets and flagged literals;
- what was verified by running, and what was not.
