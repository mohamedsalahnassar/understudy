# Commands, with what they need and what they do

All take `--project <dir>` where they use a project (default: the current folder). `--json` is there where a program may read the answer.

## Get ready

| Command | Does | Good to know |
|---|---|---|
| `setup --app <.app or .apk>` | Checks this Mac, builds the iOS helper, copies the skills, adds the MCP server to Claude Code and Codex | Asks whether an agent may explore. `--files-only` leaves the Mac alone. Safe to repeat |
| `setup --models` | Downloads the two local models (3.6 GB) and their Python environment | Only for the policies `local` and `auto`. Checked against a checksum. Can go on after a break |
| `doctor` | Says what is ready and what isn't, with the fix | `--verify-models` hashes the models |
| `devices --booted` | The simulators and emulators that can be used now | |

## Get tests

| Command | Does |
|---|---|
| `validate <files>` | Reads the files and names every mistake with its line. No device |
| `import cucumber\|wdio\|maestro\|xcuitest <path>` | Drafts from existing tests. Unclear steps are marked `TODO(import)` |
| `convert <file>` | `.feature` ↔ `.feature.md` |
| `discover init` | Asks the user 17 questions (journeys, test account, what must never be tapped) and writes `.suite/discovery.yaml` |
| `discover rules` · `discover review` | The rules in force · the page on which a person approves cases |

## Run

```bash
understudy run playbooks/login.feature.md --policy offline
understudy run playbooks/**/*.feature.md --parallel 2          # two booted devices, one playbook each
understudy run playbooks/**/*.feature.md --device "iPhone 17" --device "iPhone 17 Pro"
understudy run playbooks/**/*.feature.md --ci --shard 1/3      # this Mac does the first third
understudy run login.feature.md --scenario "Wrong password" --data email=b@example.com
```

| Option | Meaning |
|---|---|
| `--platform ios\|android` | Else the first in the playbook |
| `--policy offline\|local\|auto\|frontier` | Which models may be used |
| `--scenario`, `--tag`, `--data` | A part of it, or other data |
| `--no-memory`, `--no-record` | Don't replay, don't learn |
| `--expect-zero-model-calls` | Stop with an error instead of asking a model |
| `--ci`, `--output` | Machine-readable, strict, merged JUnit/CTRF/Markdown |
| `--tools`, `--env`, `--assume`, `--approve` | Tool catalogue, its environment, a prerequisite taken as given, a tool that needs a yes |

`prove <files>` tests the test: passes twice from a clean start without a model, and fails without its last action. Names each check that was true anyway, with its line. Exit 0 proven, 1 not, 2 could not be judged.
`report <run>` writes the reports again; `--report allure,otel,iso29119` adds formats.

## Follow the app

| Command | Does |
|---|---|
| `affected [--base <branch>] [--paths]` | Playbooks a code change may touch, files nobody tests, checks that were changed. When app code changed and nothing matches, the ones tagged `@smoke`, or all. Uses git, no model, no device |
| `run $(understudy affected --paths)` | Runs just those |
| `proposals list` · `accept` · `reject` | Changes that runs suggest, for a person to decide |
| `review export` | Accepted changes as commits on a new branch |
| `memory show\|clear <id>` | What was learned for a playbook. `export`, `import`, `sync` share it |
| `map show` · `map route` | Screens seen so far, and the way between two |

## Connect

`mcp` serves the tools to an agent: `list_playbooks`, `validate_playbook`, `run_playbook`, `affected_playbooks`, `prove_playbook`, `get_run`, `list_runs`, `list_proposals`, `import_tests`,
`doctor`; with `--explore` also `open_app`, `do_steps`, `look`, `save_case`, `review_cases`, `write_playbook`.
`tools list|search|call` is for `.suite/tools.yaml`: scripts, OpenAPI operations and MCP servers a playbook may use for prerequisites and backend checks.

## For organisations

`policy` (a signed file that caps models and network), `audit` (a log that shows tampering), `verify <run>` (are these the files the run wrote?),
`attest <run>` (what it tried to reach). Without a policy, nothing is locked.
