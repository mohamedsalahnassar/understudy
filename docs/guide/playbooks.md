# Writing playbooks

A playbook is a `.feature.md` file: a YAML header, then Gherkin written as Markdown. It reads well on GitHub and
Cucumber's own Markdown parser accepts it. The full format is in
[PLAYBOOK_FORMAT.md](../spec/PLAYBOOK_FORMAT.md). Plain `.feature` files also run, without a header.

```markdown
---
id: shop-login
title: Login
app:
  ios: com.example.shop
tags: [smoke]
data:
  email: qa@example.com
  password: secret:shop-password
---
# Feature: Login

## Background:

* Given the app is launched

`@smoke`
## Scenario: Successful login

* When I tap the "Account" tab
* And I enter "${email}" into the "email" field
* And I enter "${password}" into the "password" field
* And I tap "Log in"
* Then I should see "Your orders"

## Notes for the agent

The login button is below the keyboard on small screens.
```

## Header fields

| Key | Meaning |
|---|---|
| `id` | **Required.** Letters, digits, `. _ -`. Unique in your project: it names memory and run folders. |
| `app` | **Required.** `ios:` bundle id, `android:` package name. The app must already be installed on the device (on Android, `UNDERSTUDY_APP_UNDER_TEST=<.apk>` installs it if missing). |
| `title` | Human title |
| `platforms` | `ios`, `android`. Defaults to the keys of `app`. |
| `tags` | Tags for the whole playbook, without `@` |
| `data` | Test data, referred to as `${name}` or `<name>` |
| `reset` | `once` or `perScenario`: reset the app before the first or every scenario. See below. |
| `source` | Where an imported playbook came from |
| `notes` | Same as the notes section |
| `language` | Gherkin keyword language (`fr`, `de`, …) |
| `requires`, `provides`, `invalidates` | State predicates such as `user.logged_in(role=retail)` or `cart.items == 1`. The planner meets `requires` before the first step; see [prerequisites.md](prerequisites.md). |
| `setup`, `teardown` | Tool calls before the steps and after the playbook (`{tool, args, when}`). |
| `assertions` | Typed checks a step names as `[id]`: a tool with `expect` and `retry`, or a `judge` claim (`advisory: true` never fails). |
| `env`, `tools` | Environment profile of `.suite/tools.yaml`, and `tools: { prefer: [...], strict: false }`. |
| `launch` | `{ args: [...], env: {...} }` passed to the app at every launch. |

> **On iOS, `reset` only wipes app data if you tell the runner where the app is.** Set
> `UNDERSTUDY_APP_UNDER_TEST=/path/to/YourApp.app` and it is reinstalled. Without it, "reset" only restarts the app
> and stored data survives (the run logs a warning).
>
> **On Android, `reset` always deletes the app's data and permissions** (`adb shell pm clear`), on whatever device the
> run uses. No `.apk` is needed.
>
> Without `reset`, a scenario that does not begin with `the app is launched` continues on the previous scenario's
> screen.

## Body

| Construct | Written as |
|---|---|
| Feature, Scenario | `# Feature: Name`, `## Scenario: Name` |
| Background, Rule | `## Background:`, `## Rule: Name` |
| Step | a list item: `* Given …`, `* When …`, `* Then …`, `* And …`, `* But …` |
| Tags | a line of backticked tags above the keyword: `` `@smoke` `@auth` `` |
| Outline | `## Scenario Outline: Name` with `### Examples:` |
| Tables | Markdown tables **indented 2–5 spaces** |

Text that is none of these is ignored, so you can write explanations freely.

## Outlines

Each `Examples` row becomes its own scenario, `Name [row N]`:

```markdown
## Scenario Outline: Rejected input

* When I enter "<value>" into the "email" field
* And I tap "Log in"
* Then I should see "<message>"

### Examples:

  | value | message               |
  | ----- | --------------------- |
  | abc   | Enter a valid address |
```

## Data and secrets

- Put test data in `data`. Override it per run with `--data name=value`.
- Never write a real password as a value. Write `password: secret:<name>`. The value is read at run time from the
  environment variable `UNDERSTUDY_SECRET_<NAME>` (upper case, other characters become `_`), otherwise from the
  macOS Keychain:

```bash
security add-generic-password -s Understudy -a shop-password -w     # asks for the value
```

If it is missing the run stops before touching the device:

```
error: [secret] secret "demo-pw" not found: set UNDERSTUDY_SECRET_DEMO_PW, or add it with `security add-generic-password -s Understudy -a demo-pw -w`
```

`secret://env/NAME` (an environment variable) and `secret://keychain/<service>/<account>` work too; they are the
forms the [tool catalogue](tools.md) uses.

Secrets are masked in results and models never receive the value. Screenshots are **not** masked; see
[Security](security.md#secrets).

## Notes for the agent

A `## Notes for the agent` section is passed to models when a step needs one. Use it for short facts about the app.
It is ignored by pattern matching. Never put secrets there.

## Steps that need no model

Steps written like the [step phrasebook](../../skills/understudy-import/references/step-phrasebook.md) are matched directly.
They are fast, free, repeatable and work under `--policy offline`.

| Do | Check |
|---|---|
| `the app is launched` | `I should see "X"` |
| `I tap "X"` · `I tap the "X" tab` | `I should not see "X"` |
| `I enter "v" into the "F" field` · `I fill "F" with "v"` | `the "F" field should contain "v"` |
| `I clear the "F" field` | `the "F" field should be "v"` (exactly) |
| `I scroll down` · `I swipe left` · `I long press "X"` · `I swipe left on "X"` · `I go back` · `I wait 2 seconds` | `I should be on the "X" screen` |

When several controls share a name, say which one by what stands beside it: `I tap "Add" next to "Food"`. `"Food"`
must be on the screen exactly once, and exactly one `"Add"` must be in its row (or in its own card). Otherwise the step
fails; no other row is ever tried. In a form with repeated rows the text entered before can say which:
`I enter "3g" into the "Amount" field next to "Saffron"`.

Any other wording still works under `local`, `frontier` or `auto`, where a model interprets it.

## Checks that must never pass by mistake

Write important checks with an exact phrasebook step such as `Then I should see "Payment received"` or
`Then the "Amount" field should be "120.00"`. Those are checked without any model, with whole-word matching
against the screen. Free-form checks such as "Then the payment looks successful" go to the L3 judge. The judge
is a model and can be wrong: the local judge scored 23/24 with a screenshot and 18/24 on screen text alone in
[our benchmark](../benchmarks.md#judging-free-form-checks). Use free-form checks for convenience, never for the outcome a release depends on.

## Good and bad steps

Write what the user means, one intent per step. Do not write selectors.

| Avoid | Write |
|---|---|
| `I click //XCUIElementTypeButton[2]` | `I tap "LOGIN"` |
| `I click ~button-LOGIN` | `I tap "LOGIN"` |
| `I enter valid login credentials` | two `I enter "…" into the "…" field` steps |
| `I wait 5 seconds` after tapping | nothing: the runner waits for the screen to settle |
| `Then it works` | `Then I should see "Your orders"` |

- For buttons and texts, use the **visible text**, with its exact capitals. For text fields and switches, use the
  accessibility identifier if there is one. In React Native, many button `testID`s never reach the accessibility tree.
- A target is matched against identifier, then label or placeholder, then value (not for input fields).
- Every scenario needs at least one `Then` that states an outcome. `Then I tap "OK"` is an action and doesn't count.
  `validate` rejects a scenario without one, and a run in which nothing was checked ends as an error (exit code 2), never
  as a pass. Tag a scenario or the playbook `@action-only` if it is only meant to perform steps.
- `Then` steps are assertions. A failing assertion is never healed.

## Check and convert

```bash
understudy validate playbooks/**/*.feature.md
understudy convert login.feature -o login.feature.md     # classic Gherkin -> Markdown
understudy convert login.feature.md                      # and back, to standard output
```

`validate` reports problems with line numbers and exits 1:

```
✗ bad.feature.md
    bad.feature.md: front-matter `id` "bad id" may only contain letters, digits, `.`, `_` and `-`
    bad.feature.md: front-matter `app` is missing (platform -> bundle id or package)
    bad.feature.md:6: scenario "y" has no Then step, so it asserts nothing (tag it `@action-only` if that is intended)
    bad.feature.md:8: unknown placeholder `x` (not an Examples column and not in front-matter `data`)
```

Converting to classic `.feature` drops the YAML header and the notes.
