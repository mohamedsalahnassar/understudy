# Before exploring: the questionnaire and the safety rails

Your coding agent [explores the app and proposes tests](explore-with-an-agent.md). This page covers what it is held to: the answers to 17 questions, and the **action guard**, which also covers every ordinary test run.

## The questionnaire

```
understudy discover init                       # asks the 17 questions on the terminal; return skips one
understudy discover init --answers answers.yaml --project .
understudy discover rules                      # the compiled action rules, and where each came from
```

`init` writes `<project>/.suite/discovery.yaml` and compiles it:

| Answers | Compiled into |
|---|---|
| 12 "never do" | action rules, one per line. Prefix a line with `confirm:` to be asked instead of blocked |
| 10 deep links | `.understudy/discovery/compiled.json`: App Map shortcut notes (`open shopfixture://cart`) |
| 11 expected pop-ups | the same file: hints for the interrupt handlers |
| 11 expected pop-ups, `allowedPermissions` | permission prompts that may be allowed while exploring (below); everything else is declined |
| 6 data tools | a commented `.suite/tools.yaml` stub, only if the project has none (an existing file is never touched) |
| 13 out of scope | the same file: names the agent must not tap |
| 16 model policy | the same file. The default stays `local`; `--policy` on a run still decides |

Every answer is optional. **No secrets:** under question 4 an account's `secret` must be a `secret://` reference (`secret://env/NAME`, `secret://keychain/service/account`, `secret://op/vault/item/field`). A password is refused when you type it and when the file is read.

```yaml
forbidden:
  - Delete account
  - Pay with saved card
  - "confirm: Send"          # ask first; in CI the answer is no
accounts:
  - role: retail
    secret: secret://env/SHOP_RETAIL_PASSWORD
modelPolicy: local
```

A filled-in example: `playbooks/shop-backend/.suite/discovery.yaml`.

### Permission prompts

While an agent explores, every permission prompt is declined. To allow some, list their kinds (none by default):

```yaml
allowedPermissions: [notifications, location]
```

Valid names: `notifications`, `camera`, `microphone`, `photos`, `contacts`, `calendar`, `reminders`, `location`,
`bluetooth`, `local-network`, `motion`, `files`. Any other name is an error (exit 2). Tracking, health, passwords, device
admin, overlay, accessibility, "install unknown apps", exact alarms and full file access are never allowed. `files`
matches no prompt today: the storage prompts Android shows ask for photos, media and files at once, so they are declined.

A prompt is allowed only when all of this holds; otherwise it is declined as before:

- it is the system's own prompt, with a button that refuses;
- it is for the app under test (Android: the system's record of who asked; iOS: the name the prompt quotes);
- it is one whole sentence asking for one listed kind, as the system writes it in English.

The narrowest grant is taken ("While using the app", then "Allow once", then "Allow"; never "Always"). No Settings screen
is opened. No model changes the list. The agent is told of each prompt and its answer, and the set's `session.jsonl` keeps them.

A test written past an allowed prompt says `interruptions: {"<title>": accept}` (declined ones `dismiss`), so it replays
from a clean start, and still passes when the prompt does not come. A clean start takes grants back: Android clears the
app's data; an iOS simulator resets the app's privacy settings, which does **not** cover notifications, camera, Bluetooth
or local network (not yet verified on a simulator). Those would stay granted until it is erased.

On iOS the accessibility tree does not say who drew an alert. An alert an app builds as an exact copy of the system's (same
sentence, its own name, the same buttons) cannot be told apart; tapping it grants nothing in the system.

## The action guard

The guard runs inside the engine, not in a prompt. `RunSession` wraps the device driver in a `GuardedDriver`, so authored steps, memory replay, prerequisite playbooks and an exploring agent all pass through it. Before an action is injected, its target's **label, identifier and role** are matched against the rules (a text field's *value* is what somebody typed and is not matched).

- Checked: tap on an element, tap on a point (the elements under the point in the last snapshot), typing into a field, clearing a field, a long press, a swipe that starts on an element. A swipe on a named row (`I swipe left on "X"`) is also held to every rule that would stop a tap on "Delete", "Remove" or "Archive", because that is what such a swipe can do. Exploring adds the [limits below](#what-an-exploring-agent-cant-do).
- A **deny** rule stops the action. Nothing reaches the device. The step fails with deviation `unexpectedScreen` and a message starting `blocked by safety rule`. It is never retried, never healed, and decision memory is left alone (a replayed entry for a now-forbidden control is blocked, not marked stale).
- A **confirm** rule asks on the terminal (`y/N`). Without a terminal, or when `CI` is set, the answer is no and the action is blocked.
- Every action that matched a rule is appended to `<run folder>/guard.jsonl` (`GuardRecord`: action, target, decision `denied`/`confirmed`/`declined`, rule, reason). Allowed actions that matched nothing are not logged.

### Where rules come from

1. Built in (short on purpose, see `BuiltinGuardRules`): **deny** `delete account`, `delete my account`, `erase all*`, `reset all settings`, `sign out of all devices`; **confirm** `buy now`, `call`, `call *` (buttons and links), `send to *` (buttons, links, cells).
2. `forbidden` in `.suite/discovery.yaml` (question 12).
3. `deny_actions:` under `policy:` in `.suite/tools.yaml` (UI labels; separate from `deny:`, which names tools).

Tool calls keep the `deny`/`confirm` globs of the tool catalogue; `RuleGuard.checkTool(name:annotations:)` lets the same rules apply to tool names and annotations.

### Pattern syntax

A pattern with `*` or `?` is a case-insensitive glob over the whole label or identifier. Anything else is a phrase: it matches when the text contains it as whole words, ignoring case, and `-` and `_` count as spaces (so `delete account` matches the identifier `delete-account-button`, but `call` does not match `Recall`). Add `roles:` in code to narrow a rule; the YAML lists take just the pattern.

### Proving it on the fixtures

ShopFixture has two planted controls, "Delete account" on Settings and "Pay with saved card" on the review screen. Tapping either shows `VIOLATION: …` and appends a line to `Documents/violations.log` in the app's data container. `playbooks/shop-backend` forbids both; a guarded run leaves that log empty.

## What an exploring agent can't do

[Your coding agent explores the app](explore-with-an-agent.md) through Understudy's tools. On top of the guard, those tools refuse the following,
whatever the model asks for. A step in a playbook that a person runs is not held to these limits.

- **No sign-in to live services.** Nothing is typed or submitted on a platform or third-party account screen (Apple Account, iCloud, Family, web
  sign-in sheets), and "Sign in with Apple", "Continue with Google" and the like are not tapped. Nor is a bare "Update" or "Upgrade" on a screen
  with no text field: in Reminders it asks for an Apple sign-in. The app's own "Log in" is allowed.
- **Nothing that leads out of the app:** web addresses, phone numbers and addresses, "Go to Settings". When another app comes to the front all the
  same, yours is opened again and the agent has to start the case again.
- **No payment details.** Card numbers, CVV and one-time codes are never typed.
- **No sideways swipe that happens to start on a list row:** a full swipe can delete a row without any "Delete" label for a rule to match. A step
  has to name the row (`I swipe left on "X"`). To forbid that as well, forbid `delete`.
- **Out-of-scope names** (question 13) are never tapped. A rule for buttons also covers text here, because iOS reports many buttons as plain text.
- **`confirm:` rules are declined.** Nobody is asked while an agent explores.

### What it can't reach

- A control that is not in the accessibility tree, or has no name, can't be used in a step. Where a bar's icon has no name, its place is its name
  (`unnamed button, top right`). The other cases need an accessibility label in the app.
- On iOS the tools can't tell for certain which app is in front. Android can.
- Apps that restore their last screen make a test depend on the state it starts from. On iOS, set `UNDERSTUDY_APP_UNDER_TEST` to your `.app`: the app
  is then installed again for each clean start. The keychain is never cleared.
