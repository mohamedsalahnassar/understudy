# Playbook format v0.1

A playbook is a UTF-8 text file with the extension `.feature.md`:

1. **front-matter**: YAML between two `---` lines, at the very top;
2. a **body**: Cucumber's [Markdown with Gherkin](https://github.com/cucumber/gherkin/blob/main/MARKDOWN_WITH_GHERKIN.md) (MDG);
3. optionally a **`## Notes for the agent`** section, which is not Gherkin.

Plain `.feature` files (classic Gherkin) are accepted too, without front-matter or notes.

## Example

````markdown
---
id: shop-login
title: Login
app:
  ios: com.example.shop
  android: com.example.shop
tags: [smoke]
data:
  email: qa@example.com
  password: secret:shop-password
---
# Feature: Login

Signed-in users land on their orders.

## Background:

* Given the app is launched

`@smoke`
## Scenario: Successful login

* When I tap the "Account" tab
* And I enter "${email}" into the "email" field
* And I enter "${password}" into the "password" field
* And I tap "Log in"
* Then I should see "Your orders"

## Scenario Outline: Rejected input

* When I enter "<value>" into the "email" field
* And I tap "Log in"
* Then I should see "<message>"

### Examples:

  | value | message               |
  | ----- | --------------------- |
  | abc   | Enter a valid address |

## Notes for the agent

The login button is below the keyboard on small screens.
````

## Front-matter

JSON Schema: `docs/spec/playbook.schema.json`.

| Key | Type | Meaning |
|---|---|---|
| `id` | string, required | `[A-Za-z0-9._-]`, unique in the project. Names decision memory and run folders. |
| `title` | string | Human title. |
| `app` | map, required | `ios:` bundle id, `android:` package name. |
| `platforms` | list | `ios`, `android`. Defaults to the keys of `app`. Each needs an `app` entry. |
| `tags` | list | Playbook-wide tags, written without `@`. |
| `requires`, `provides`, `invalidates` | list | State predicates: `name`, `name(k=v, …)`, optionally `op value` with `==`, `!=`, `>=`, `<=`, `>`, `<`. `requires` are met before the first step (see `docs/guide/prerequisites.md`). |
| `setup`, `teardown` | list of `{tool, args, when}` | Tool calls before the steps (a failure blocks the run) and after the playbook (always; skipped when the `when` value is empty). |
| `assertions` | map id → `{tool, args, expect, retry: {every, for}}` or `{judge, advisory}` | Typed checks a step references as `[id]` at its end. `expect` maps a path (`$.a.b`, `$.lines[0].sku`) to a value. |
| `env` | string | Environment profile of `.suite/tools.yaml`. |
| `tools` | `{prefer: [...], strict: bool}` | Ranking hints for tool search; `strict` limits tools to `prefer`. |
| `launch` | `{args: [...], env: {...}}` | Launch arguments and environment of the app (iOS: `SIMCTL_CHILD_` variables; Android: string extras). |
| `stubs` | `{upstream, routes: [{on, status, headers, body, delay, times, drop, pass}]}` | Answers for the app's server. `{{stubs.url}}` and `{{stubs.port}}` can be used in `launch`. See `docs/guide/playbooks.md`. |
| `covers` | list of paths or globs | The code this playbook answers for. Read by `affected`. |
| `data` | map | Test data. See below. |
| `source` | string | Provenance of an imported playbook (file and commit). |
| `notes` | string | Fallback for the notes section. |
| `reset` | `perScenario` \| `once` | Reset app state before every scenario, or once. Without it the app is launched once. |
| `interruptions` | `dismiss` \| `accept` \| `fail`, or a map | What to do with a pop-up that no step asked for. See below. |
| `language` | string | Keyword language of the body (`fr`, `de`, …). MDG has no `# language:` line. |

Unknown keys are kept in `PlaybookMeta.extra` (scalars as written, lists and maps as JSON). Scalar values are read
**as written**: `007` stays `007` and `true` stays `true`. Only in `stubs` do plain numbers, `true`, `false` and `null` keep their type, because they are sent as JSON.

### Test data and secrets

- Steps refer to data as `${name}` or `<name>`. In a Scenario Outline, `<column>` is filled from `Examples` first.
- `data` values starting with `secret:` are references, resolved at run time: from the environment variable
  `<CLINAME>_SECRET_<NAME>` (upper case, other characters as `_`), otherwise from the macOS Keychain (generic
  password, service = product name, account = name). `secret:keychain/x` and `secret:env/x` also name `x`.
- Secret values are never written to results, logs or memory, and models never see them.
- `secret://env/NAME` and `secret://keychain/<service>/<account>` are references too.
- Never write a real credential as a literal.
- In `requires`, `setup`, `teardown` and `assertions`, `{{data.x}}`, `{{captured.x}}` and `<column>` are filled in;
  references reach the tool catalogue as written and are resolved there.

### Step annotations

- A step ending in `[id]` runs the typed check `assertions.id` instead of reading the screen. `validate` reports an
  `[id]` that names no declared assertion.
- The tools `app.database`, `app.file`, `app.preference` and `app.requests` are built in and need no catalogue. They only read.
- A step ending in `, captured as name` reads a value off the screen into `captured.name`: text shaped like the
  backticked example in the step (`` `A-12345678` ``), else the text next to the bold or quoted label.

### Interruptions

```yaml
interruptions:
  "access your camera": accept     # part of the pop-up's text, case ignored; the longest match wins
  "Rate this app": dismiss
  default: fail                   # every other pop-up; `interruptions: fail` alone means the same
```

- `dismiss` presses the refusing button ("Don't Allow", "Not now", "Cancel", …), `accept` the agreeing one ("Allow", "OK",
  …). If no button clearly means that, nothing is pressed. The only button of a pop-up named in the map is always pressed.
- Without the key, a short list of harmless prompts is refused (notifications, tracking, rating, software update, saving a
  password), and any other pop-up that keeps a step from finding its target fails it with `unexpectedScreen`.
  An unanswered permission prompt fails every step that is not about it.
- A step that names one of the pop-up's buttons, or speaks of an alert, message or permission, is about the pop-up. Nothing
  is done for it.
- The app's own messages are evidence. A check is always made with the message on screen first. It is closed only if the map names
  it and the check didn't depend on it: `I should see "Cart"` may look behind it, `I should not see "error"` fails on a pop-up that
  says "error". A free-form check never closes one. `default: dismiss` and `default: accept` cover system prompts only here.
- A system prompt that is open before the run starts, or after its last step, is answered by the same rules and reported. If
  nothing says how, the run ends with an `infrastructure` error.
- Other steps do close the app's messages under such a `default`, an error message too. It is in the report, but the run goes on. Name
  the pop-ups you expect if that matters.

## Body

The rules of MDG, as implemented:

| Construct | Written as |
|---|---|
| Feature | `# Feature: Name` (without it, the first line of text is the name) |
| Rule | `## Rule: Name` |
| Background | `## Background:` |
| Scenario | `## Scenario: Name` |
| Outline | `## Scenario Outline: Name` plus `### Examples:` |
| Step | a list item: `* Given …`, `* When …`, `* Then …`, `* And …`, `* But …` (`-` and `+` work too) |
| Tags | a line of backticked tags above a keyword: `` `@smoke` `@auth` `` |
| Data and Examples tables | GFM tables **indented 2–5 spaces**; the `---` row is ignored. Cells: `\|`, `\\`, `\n` |
| Doc string | a fenced code block after a step |

- Heading levels 1–6 all work. Anything that is not one of the above is prose and ignored.
- `<!-- … -->` comments, including multi-line ones, are ignored. Importers use them to keep the original step.
- There is no `*` step keyword in Markdown (`*` is the list bullet).

### Meaning

- Background steps are prepended to every scenario (feature background first, then the rule's).
- Each `Examples` row becomes its own scenario named `<name> [row N]`.
- `And`, `But` and `*` take the Given/When/Then of the step before them.
- Scenario tags include the feature's, the rule's and the Examples block's tags, with `@`.
- The tag `@action-only`, on a scenario or in front-matter `tags` (there without `@`), declares that a scenario only
  performs steps. Without it, a scenario that checked nothing never passes.
- `Then` steps are assertions. **A failing assertion fails the step and is never healed.**

### Notes for the agent

A heading `## Notes for the agent` (any level, any case) starts a section that runs to the next heading of the same
or a higher level. It is stored verbatim in `PlaybookMeta.notes` and given to models as context. To stay readable by
other Gherkin tools, which do not know this section, put code inside a blockquote (`> ```ts`) and avoid list items
that start with a step keyword. Never put secrets in notes.

## Steps the runtime resolves without a model

See `step-phrasebook.md` (in `skills/understudy-import/references/`). Any other phrasing is valid but needs a model lane.

## Validation

`validate` reports: missing or malformed `id`; missing `app` or an app id for a declared platform; no scenarios;
duplicate scenario names (after outline expansion); scenarios without steps or without a `Then` that states
an outcome (unless tagged `@action-only`); placeholders
that are neither an Examples column nor a `data` key; predicates that don't parse; `[id]` steps without a declared
assertion; and `expect` paths outside the supported subset. Tools the catalogue doesn't list are a warning at run time. Parse errors carry `file:line`.

## Conversion

`convert` turns `.feature` into `.feature.md` and back. Steps, tags, rules, outlines, tables, doc strings,
descriptions and comments survive. Losses: `*` steps become `Given`/`And` in Markdown; front-matter and notes have no
classic form; `"""` doc strings become fenced blocks. `docs/spec/CONFORMANCE.md` records what is tested.
