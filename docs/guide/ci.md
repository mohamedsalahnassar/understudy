# Running in CI

`understudy run --ci` is the same run as on your desk, for a job that nobody watches.

```bash
understudy run playbooks/*.feature.md --ci --output ui-test-results
```

## What `--ci` changes

| | |
|---|---|
| **Models** | Policy `offline` unless you pass `--policy`: steps must be in [memory](running.md#decision-memory) or in the wording the runner knows |
| **Checks before the first run** | Every playbook must be valid and finished: drafts with `@import-todo` or `TODO(import)` notes are refused. One problem stops the whole job with exit code 2. |
| **Output** | Standard output is one JSON object per line. The lines for people go to standard error. |
| **Reports** | One set for the whole job in `--output` (default `.understudy/ci`) |

There is no window and no question to answer.

## Exit codes

| Code | Meaning | What to do |
|---|---|---|
| 0 | Every playbook passed | |
| 1 | A test failed | Look at the app |
| 2 | Something could not be judged: device, model, a refused playbook, or reports that could not be written | Look at the runner |
| 3 | Everything passed, but a step needs review (below) | Decide on the proposal |
| 4 | Blocked: a [prerequisite](prerequisites.md) could not be met, `setup` failed, or the backend was unreachable for a backend check | Look at the backend or the test environment, not the app |
| 64 | Wrong arguments | |

With several playbooks the worst code wins, in this order: 2, 1, 4, 3, 0. So 2 hides a 1, and a failure hides a
blocked run. The reports show all of them.

A blocked run is reported as skipped: JUnit `<skipped message="blocked: …"/>`, CTRF `status: skipped` with the reason
in `extra.blocked`, and a banner in `summary.md` and the HTML report. Backend checks and the plan are in the reports
too (request and response, redacted). The tool catalogue (`.suite/tools.yaml`) is found next to the playbooks; give
`--env` and `--approve` as on the command line, and export the variables its `secret://env/…` references name.

## A step that needs review

If everything passed but a step worked only in another way than the approved one, `--ci` exits with **3**, so the job
does not look green before anyone has looked. Decide with `proposals accept` or `reject`, or pass `--accept-pending` to
get 0 (see [needs review](running.md#needs-review)).

## The output folder

```
ui-test-results/
  junit.xml   ctrf.json   summary.md      # all playbooks of this job together
  summary.json                            # the same object as the last line of standard output
  runs/20261220-014943-wdio-login/        # everything one run wrote, see Reports
```

A playbook that never got to a device is in the reports as an **error**, so a job that reads only `junit.xml` can't look
green by mistake. Start with an empty folder: the files at the top are replaced, but old runs stay in `runs/`.

## The JSON lines

The lines are the events of [`events.jsonl`](reports.md), one run after another, and then a summary:

```json
{"summary":{"exitCode":1,"status":"failed","output":"…","junit":"…","ctrf":"…","runs":[
  {"playbook":"…","status":"failed","runId":"…","runDir":"…","scenarios":1,"scenariosPassed":0,"modelCalls":0,"memoryHits":8,"durationMs":14210}]}}
```

(Shown on several lines; it is one.) A run without a result has an `error` instead of a run folder. `--json` without
`--ci` prints the same lines and changes nothing else.

## Known starting state

When the job starts from a state the playbooks' `requires` would otherwise set up, say so with
`--assume <predicate>` (repeatable), e.g. `understudy run --ci --assume logged-in …` for a pre-created account. The
planner then skips probing and satisfying that fact. See [prerequisites](prerequisites.md#assuming-a-fact).

## The Mac

Use a self-hosted Mac with Understudy, and Xcode or the Android SDK. [Reports and CI](reports.md#ci-on-a-self-hosted-mac)
lists what it needs. No macOS permission is involved, so the whole set-up can be scripted:

```bash
understudy setup --no-explore
```

Two jobs on one Mac must not use the same simulator at the same time.

## Faster

`--parallel 2` uses two booted simulators, and `--shard 1/3` gives this job a third of the playbooks, for three Macs in a build matrix. The merged reports of a job hold what that job ran.
Only what a pull request touches: `understudy affected --paths`. If app code changed and no playbook matches it, that prints those tagged `@smoke` too, or all if nothing matched. Run the whole suite before a release all the same.

## GitHub Actions

[examples/ci/github-actions.yml](../../examples/ci/github-actions.yml) is a complete workflow for a Mac of your own. This repository runs one on GitHub's Macs every week:
[device-tests.yml](../../.github/workflows/device-tests.yml), with the [results](https://github.com/mohamedsalahnassar/understudy/actions/workflows/device-tests.yml).

## Memory in CI

A fresh checkout has no memory, so `offline` works only for playbooks in the
[wording the runner knows](playbooks.md). If a playbook needs models, either allow them with `--policy local`, or
restore `.understudy/memory/` from a run that passed.
