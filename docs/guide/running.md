# Running

## Commands

| Command | Does |
|---|---|
| `run <playbooks>…` | Run playbooks on an iOS simulator or Android emulator |
| `prove <playbooks>…` | [Test the tests](#prove): each must pass twice without a model, and fail without its last action |
| `affected [--base <branch>] [--paths] [--json]` | [Which playbooks may a code change touch](verify-with-your-agent.md#affected-finds-more-if-you-tell-it-more), and what has none |
| `validate <files>…` | Check playbooks without running |
| `convert <input> [-o <file>]` | `.feature` ↔ `.feature.md` |
| `import cucumber\|wdio\|maestro\|xcuitest <path> […]` | [Draft playbooks](importing.md) from existing tests |
| `mcp [--allow-frontier]` | Start the [MCP server](mcp.md) for coding agents |
| `devices [--booted]` | List iOS simulators, plus Android devices and emulators if `adb` is installed |
| `doctor [--project <dir>] [--json]` | [Check the setup](install.md#check-your-setup) |
| `memory show <playbook-id> [--project <dir>]` | List remembered steps |
| `memory clear <playbook-id> [--project <dir>]` | Forget them |
| `report <run-dir>` | Write the reports again from `result.json` |

## `run` options

| Option | Meaning |
|---|---|
| `--project <dir>` | Folder that holds `.understudy/` (default: current) |
| `--device <id or name>` | Simulator UDID or name; Android serial or emulator name. Default: the first booted device of the platform. Repeat it to use several |
| `--parallel <n>` | Run on up to this many booted devices at the same time. See [below](#several-at-the-same-time) |
| `--shard <i/n>` | Run only this part of the playbooks, for several Macs |
| `--platform ios\|android` | Default: the first of the playbook's `platforms`. An Android device also needs `--platform android` |
| `--policy offline\|local\|frontier\|auto` | Which models may run. **Default: `local`** |
| `--scenario <text>` | Only scenarios whose name contains the text |
| `--tag <tag>` | Only scenarios with this tag (repeatable; matches playbook tags too) |
| `--data name=value` | Override test data (repeatable) |
| `--no-memory` | Do not replay memory. It is still written. |
| `--no-record` | Do not write memory |
| `--expect-zero-model-calls` | Error out instead of calling a model |
| `--no-evidence` | Do not save per-step PNGs or UI trees. Model requests are independent. |
| `--allow-sensitive-screenshots` | Allow unmasked images of sensitive screens in vision and judge requests |
| `--strict` | Refuse playbooks that are [unfinished import drafts](importing.md): tagged `@import-todo`, or with `TODO(import)` notes. Without it they run with a warning |
| `--ci` | For [CI](ci.md): machine-readable output, `--strict`, merged reports in `--output`, policy `offline` unless set, every playbook checked before any device is touched |
| `--output <dir>` | With `--ci`: where the merged `junit.xml`, `ctrf.json`, `summary.md` and `summary.json` go |
| `--accept-pending` | With `--ci`: exit 0, not 3, when a step [needs review](#needs-review) |
| `--json` | Print progress and the result as JSON lines |
| `--tools <path>` | Tool catalogue for [prerequisites and backend checks](prerequisites.md) (default: the first `.suite/tools.yaml` above the playbook) |
| `--env <name>` | Environment profile of the catalogue (default: the playbook's `env:`, else the first profile) |
| `--assume <predicate>` | Treat a prerequisite as already true for this run (repeatable), e.g. `--assume logged-in`; the planner neither probes nor satisfies it. See [prerequisites](prerequisites.md#assuming-a-fact) |
| `--approve <tool>` | Allow a tool the catalogue's policy lists under `confirm:` (repeatable) |

Press Ctrl-C once to stop and still get a report; twice to give up.

## Several at the same time

```bash
understudy run playbooks/**/*.feature.md --parallel 2                                    # any two booted devices
understudy run playbooks/**/*.feature.md --device "iPhone 17" --device "iPhone 17 Pro"    # these two
understudy run playbooks/**/*.feature.md --shard 1/3                                     # this Mac's third
```

Each device takes the next playbook when it is free; a playbook is never split. Lines of output start with the device's name. If one device has an app that another lacks, set `UNDERSTUDY_APP_UNDER_TEST`, and it is installed.

- Six short tests took 73 s on one simulator and 45 s on two, on an M1 Pro with 16 GB. A Mac has a limit: with too many simulators, all get slow, and tests with a time limit fail.
- Tests that share an account or a backend can disturb each other. Give them data of their own, or don't run them together.
- Under an [org policy](organisations.md#org-policy), one at a time: its records are one chain.

## `prove`

```bash
understudy prove playbooks/checkout.feature.md
```

It answers whether a test is worth trusting. The test has to pass twice (`--times`) from a clean start without a model. Then it runs once more **with the last action of each scenario left out**, and has to fail at a check: a pop-up in the way or a stopped app is no proof. It also names
steps in free wording, which replay what a model once decided. Exit code: 0 proven, 1 not proven, 2 could not be judged.

Then it looks at **each check**, not only the last ones. Was it true already before the steps in front of it? The answer comes from the screens of the passing run, so it takes no extra run.

| It says | Meaning | Do |
|---|---|---|
| made true by the steps before | A step in front of it made it true | Nothing |
| it was true already | It holds whether or not those steps worked | Name something they cause, unless it is meant that way: "I am still on this page" |
| it is about the starting point | Nothing is done before it | Nothing, if you mean to check where the test begins |
| no screen showed that text | `I should not see "Eror"` holds on every screen | Look at the spelling |
| the screens can't tell | A check of the backend, free wording, a secret, or a screen that wasn't kept | Judge it yourself |

This doesn't change the verdict or the exit code: a check like that can be there on purpose.

The proof is kept in `.understudy/proofs` with the file's checksum, and `affected`, `list_playbooks` and the skills show whether it still counts. It says nothing about whether the
test checks the *right* thing.

## Model policies and what leaves the Mac

Each step tries the cheapest method first: memory, then pattern matching, then whatever the policy allows
(see [lanes](models.md)).

| Policy | May use | Leaves the Mac |
|---|---|---|
| `offline` | Memory, pattern matching | Nothing |
| `local` (**default**) | + local models (server on `127.0.0.1`) | Nothing |
| `frontier` | Memory, pattern matching, ChatGPT via Codex; checks judged by Claude Haiku when `claude` is installed | Screenshots and screen text go to OpenAI; screenshots of judged checks go to Anthropic |
| `auto` | Local first, ChatGPT when local cannot resolve a step | **May send screenshots and screen text to OpenAI or Anthropic** |

> The default, `local`, sends nothing to OpenAI or Anthropic. Only `--policy frontier` and `--policy auto` do, and you have to
> ask for them. An organisation can forbid them with a signed [org policy](organisations.md#org-policy).

What a ChatGPT request can contain:

| Request | Sent |
|---|---|
| Deciding a step | The step, visible UI elements as text, the playbook's notes and `data` (secrets as `${name}` placeholders), recent step texts |
| Finding a target by sight | A screenshot and the step text |
| Judging a check | The claim and a screenshot (or the UI text if there is no screenshot) |

By default, local and frontier vision skip a screen and the judge receives only UI text when a secure field has a
value, a known secret appears in a label or value, or any input remains visible after a secret entry in this scenario.
Field references can change, so this includes unrelated inputs. `--allow-sensitive-screenshots` overrides that check.
Detection depends on the accessibility tree and cannot catch everything drawn on screen. Images are never masked.
`--no-evidence` controls storage in the run folder only. See [Security](security.md#secrets).

## Decision memory

After a step passes, `.understudy/memory/<playbook-id>.json` stores what was done: the target's identifier or label
and role, never a screen position when a named element exists. Secrets are stored as `${name}`.

A memory entry is **not used** when:

| Situation | What happens |
|---|---|
| The step text, its keyword, table or doc string, the scenario name, platform or `id` changed | New key, resolved again |
| A plain data value or the name of a secret in the step changed | New key, resolved again |
| The target has the same identifier but another label | Resolved again |
| Several elements look like the target, and the texts around the remembered one changed (a reordered list) | Resolved again |
| The screen differs and the target is not a single, named element | Resolved again |
| The remembered target is gone before anything was touched | Resolved again in the same run; the entry stays |
| A scenario that used it failed twice in a row | Resolved again. Actions are kept to compare with, judged claims are dropped |
| A model taught it during a scenario that then failed | Entry dropped |

If resolving again leads to a **different** control than the remembered one, memory is not changed: the step is marked pending
review and a proposal is filed. See [When the app changes](app-changes.md).

Each entry also keeps the names and places (no field contents) of what was on its screen. When that screen turns into another one
for the App Map, all entries recorded on it are marked `stale`. They are still replayed where their target is found by name, and
the mark goes away once a scenario that used them passes.

Assertions always check the live screen. A check that a model interpreted as a concrete test (for example "is X
visible") is remembered and replayed without a model.

A free-form claim that a judge approves is compiled into a check without a model: a fingerprint of everything the UI tree said on
that screen, its order, what contains what and how the parts lie relative to each other. A page that only shifted, or another
time or battery level in the status bar, still matches. A later run passes the claim without a model only if it reaches that
content (it waits up to 3 s); any other difference goes back to the judge, and a no from the judge fails the step. The whole
screen counts, not only the words the claim is about, so a changing date or price on it means a judge call on every run. These are judged on every run: claims about looks, position or drawn states
(colour, icon, "at the bottom", "is selected"; detected from English words only), claims about screens with pictures or
controls the UI tree has no text for, and steps that also perform an action.

Memory files written by an older version are ignored, so the first run after an update learns again.

Two consequences:

- A wrong "yes" from the judge is replayed too. `memory clear` or `--no-memory` gets a fresh judgement.
- A change that shows only in pixels goes unnoticed if the step's wording does not mention looks.

iOS and Android remember their steps separately.

Memory is a cache: delete it at any time (`memory clear`). It is safe to keep out of git; cache it in CI if you want
replays there.

## Exit codes

| Code | Meaning |
|---|---|
| 0 | Passed |
| 1 | A step failed |
| 2 | The run could not be judged: device, missing secret, invalid playbook, an import draft with `--strict`, a system prompt nobody said how to answer before or after the run, or `--expect-zero-model-calls` violated |
| 3 | Only with `--ci`: everything passed, but a step [needs review](#needs-review). `--accept-pending` makes this 0 |
| 4 | Blocked: a [prerequisite](prerequisites.md) could not be met, `setup` failed, or a backend check found the backend unreachable. The app was not judged; teardown still ran |
| 64 | Wrong command-line arguments |
| 130 | Interrupted twice |

With several playbooks, each gets its own run folder and the worst code wins, in this order: 2, 1, 4, 3, 0.

## Prerequisites and the plan

A playbook with `requires` gets a plan before its first step: each predicate is met from the device session's cache,
a read-only probe, a tool fast path, a provider playbook or an App Map route, and the plan is printed. See
[prerequisites.md](prerequisites.md).

If a step needs a model that is unavailable (server not started, ChatGPT limit reached) and nothing else resolves it,
the result is an infrastructure error (exit 2), not a test failure. The message names the model and the cause.

## Needs review

A run can be `passed` and still have a step that worked only in another way than the approved one, for example a button
that was renamed. The run then carries the warning `needs review`, shown in the terminal, the reports, and a
[proposal](review.md) waits. `run --ci` exits with 3 until someone decides, or with `--accept-pending`.

A step that names a control in quotes (`I tap "Place order"`) fails if nothing by that name is on screen, rather than
letting a model tap something else.

## How iOS is driven

A small test helper of the tool's own (`companion/ios`) runs on the simulator as an XCTest session and is spoken to over `127.0.0.1`. It
reads the screen, taps, swipes and enters text. `understudy setup` builds it once for each Xcode version; a run starts it in 3 to 12 s.
Several playbooks in one command share it.

- Text is set directly in the field, then read back; when an app doesn't accept that, it is typed.
- The on-screen keyboard is kept away during a run, so that it covers nothing.
- One XCTest session at a time can run on a simulator. Don't run Xcode's UI tests on it meanwhile.

## Permission prompts

A playbook answers prompts as its front matter says. While an agent explores, prompts are [refused unless the questionnaire lists their kind](discovery.md#permission-prompts).

## Run folder

```
.understudy/runs/20261220-014943-wdio-login/
  report.html      result.json    events.jsonl
  junit.xml        ctrf.json      summary.md
  steps/001.png    steps/001.tree.json    …
```

See [Reports](reports.md).

## Environment variables

| Variable | Meaning |
|---|---|
| `UNDERSTUDY_APP_UNDER_TEST` | Absolute path. iOS: `.app` to reinstall when a playbook asks for `reset`; the app's data and app group containers on the simulator are emptied and its saved preferences cleared (the keychain is kept). Costs about 2 s per reset. Android: `.apk` to install if the app is missing |
| `ANDROID_HOME`, `ANDROID_SDK_ROOT` | Android SDK, if it is not in `~/Library/Android/sdk` or Homebrew |
| `UNDERSTUDY_SECRET_<NAME>` | Value of `secret:<name>` |
| `UNDERSTUDY_CODEX` | Path to the `codex` binary |
| `UNDERSTUDY_PYTHON` | Python with the model packages |
| `UNDERSTUDY_SIDECAR`, `UNDERSTUDY_SIDECAR_PORT` | Model server script and port (default 8765, or a free one when another run uses that) |
| `UNDERSTUDY_BAR_READER=0` | iOS: do not read navigation-bar, toolbar and tab-bar buttons with XCTest (see below) |
| `UNDERSTUDY_FAKE_DEVICE=1` | Simulated device, for trying the tool without a simulator. Its results say nothing about your app. |
