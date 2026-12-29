# Reports and CI

Every run writes these into its [run folder](running.md#run-folder):

| File | For |
|---|---|
| `report.html` | People. Steps, lanes, timings, screenshot thumbnails. Keep it with `steps/`: images are linked, not embedded. |
| `junit.xml` | CI test views. One suite per playbook, one test case per scenario, step log in `system-out`. |
| `ctrf.json` | [Common Test Report Format](https://ctrf.io) tools, with per-step lane and model calls |
| `summary.md` | CI job summaries and pull-request comments |
| `allure-results/` | Only with `--report allure`: [Allure](#allure-results) result files |
| `trace.otlp.json` | Only with `--report otel`: an [OpenTelemetry trace](#opentelemetry-trace) |
| `iso29119.pdf` | Only with `--report iso29119`: a [completion report and incident reports](#iso-29119-style-pdf-reports) as one PDF |
| `result.json` | The full record; all reports are generated from it |
| `events.jsonl` | The live event stream |
| `steps/NNN.png`, `NNN.tree.json` | Screenshot and UI tree after each step |
| `steps/NNN.crash.ips`, `NNN.crash.txt` | The crash report (iOS, Android), when the app crashed during that step |
| `steps/popup-NN.png` | Each pop-up that was [closed for you](../spec/PLAYBOOK_FORMAT.md#interruptions), just before its button was pressed |

Write them again, for example after upgrading:

```bash
understudy report .understudy/runs/<run folder>
```

An error is reported as `failed` in CTRF (with `rawStatus: error`) so that a gate on failures cannot miss it.
ISO 29119-3 style PDF reports are [below](#iso-29119-style-pdf-reports), with Allure and OpenTelemetry.

## Allure results

```bash
understudy run playbooks/login.feature.md --report allure
understudy report .understudy/runs/<run folder> --report allure     # again, from result.json
```

Writes `allure-results/` into the run folder: one `<uuid>-result.json` per scenario, `<uuid>-attachment.png` for each
screenshot, a `<uuid>-container.json` for prerequisite, setup and teardown tool calls, and `environment.properties`.
Point any Allure report builder at the folder (`allure generate allure-results`). The uuids are derived from the run id, so
rendering the same run again gives the same file names, and the folder is replaced rather than added to.

| Understudy | Allure status |
|---|---|
| passed | `passed` |
| failed (the app did not do what the playbook expects) | `failed` |
| failed because of infrastructure or a failed action | `broken` |
| error (the agent or a model failed) | `broken` |
| skipped, including a [blocked](prerequisites.md) run | `skipped`, with the reason in `statusDetails.message` |

Allure's statuses are `passed`, `failed`, `broken`, `skipped` and `unknown`; "broken" means the test could not check the
product, which is why errors and environment problems are not reported as product failures.

Each scenario has its steps nested: a step holds its screenshot, the pop-ups that were closed for it and its backend tool calls.
Labels: `feature`, `suite` (the playbook id), `parentSuite` and `platform` (ios/android), `device`, `policy`, `tag`, `lane`
(each lane used), `healed` (a step passed after a recorded app change), `pendingReview` and `flaky` (a tool call passed only on a
retry, or the scenario is tagged `flaky`). An outline row `Name [row 2]` is the test `Name` with parameter `row=2`; the result
file stores the row number, not the example values.

## OpenTelemetry trace

```bash
understudy run playbooks/login.feature.md --report otel
understudy run playbooks/login.feature.md --otlp-endpoint http://localhost:4318      # also send it
```

Writes `trace.otlp.json` (OTLP/JSON `resourceSpans`): one root span per run, a span per scenario, a span per step and a span
per tool call under its step. The trace id and the step span ids are the ones sent to tool servers in the W3C `traceparent`,
so a tool server that continues the trace shows its own spans under the step. Spans for prerequisite, setup and teardown calls
hang off the root.

Attributes follow the [semantic conventions](https://opentelemetry.io/docs/specs/semconv/registry/attributes/test/) (Development
stability): `test.suite.name`, `test.suite.run.status` (`success`, `failure`, `skipped`, `aborted`), `test.case.name` and
`test.case.result.status` (`pass`, `fail`; the registry has no value for a skipped case, so it is `skipped`). Understudy adds
`understudy.lane`, `understudy.memory_hit`, `understudy.model.name`, `understudy.model.latency_ms`, `understudy.model.tokens.prompt`
and `.output`, `understudy.tool.*`, `understudy.deviation` and `error.type`.

Never in a span: typed text, tool arguments or results, screen text or error messages. Quoted text in a step name becomes
`"…"`, so `I enter "secret" into the "Password" field` is `I enter "…" into the "…" field`.

`--otlp-endpoint` sends the same document to a collector over OTLP/HTTP JSON (`POST <url>/v1/traces`; a URL with a path is used
as written). It is **off by default** and counts as network egress: it is refused under `--policy offline` (and so under `--ci`
unless you pass another policy), and under `local` unless the collector is on this Mac (`localhost`, `127.*`, `::1`). A
collector that cannot be reached is reported on standard error and never fails a test run; `understudy report … --otlp-endpoint`
exits 2 in that case.

## Example summary

```markdown
## Login with a wrong expectation: failed

0 of 1 scenarios passed in 11.0 s on iPhone-17 (iOS 27.3), policy `offline`. Model calls: 0. Memory hits: 0.
…
- **Successful Login shows a greeting that does not exist**, step 8 (assertionFailed): `And I should see "Welcome back, tester!"`
  "Welcome back, tester!" is not on screen
```

## CI on a self-hosted Mac

> **These snippets have not been run in any CI system yet.** The command in them has. If you try one, tell us how it went.

The runner needs:

- a Mac set up as in [Install](install.md);
- the app under test installed on a booted simulator or emulator by an earlier job step.

A simulator needs a user's login session, so run the agent as a logged-in user, not as a system daemon. A locked screen has not been tried.

The job step is the same everywhere. `--ci` runs offline unless you pass `--policy`, refuses unfinished import drafts, and writes merged reports to `--output` (see [CI](ci.md)):

```bash
understudy doctor && understudy run playbooks/*.feature.md --ci --output reports
```

### GitHub Actions

```yaml
jobs:
  ui-tests:
    runs-on: [self-hosted, macOS]
    env:
      UNDERSTUDY_SECRET_SHOP_PASSWORD: ${{ secrets.SHOP_PASSWORD }}
    steps:
      - uses: actions/checkout@v5
      # boot the simulator and install your app here
      - run: understudy run playbooks/*.feature.md --ci --output reports
      - if: always()
        run: cat .understudy/runs/*/summary.md >> "$GITHUB_STEP_SUMMARY"
      - if: always()
        uses: actions/upload-artifact@v4
        with:
          name: ui-test-runs
          path: .understudy/runs/
          include-hidden-files: true
```

### GitLab CI

```yaml
ui-tests:
  tags: [macos-ui]
  script:
    - understudy run playbooks/*.feature.md --ci --output reports
  artifacts:
    when: always
    paths: [.understudy/runs/]
    reports:
      junit: .understudy/runs/*/junit.xml
```

### Jenkins

```groovy
pipeline {
  agent { label 'macos-ui' }
  stages {
    stage('UI tests') {
      steps { sh 'understudy run playbooks/*.feature.md --ci --output reports' }
    }
  }
  post {
    always {
      junit '.understudy/runs/*/junit.xml'
      archiveArtifacts artifacts: '.understudy/runs/**', allowEmptyArchive: true
    }
  }
}
```

Start each job with an empty `.understudy/runs/`, or old runs are reported again. Keep `.understudy/memory/`
between jobs if you want replays.

## ISO 29119-style PDF reports

```bash
understudy run playbooks/login.feature.md --report iso29119
understudy report .understudy/runs/<run folder> --report iso29119     # again, from result.json
understudy report --suite .understudy/runs --report iso29119          # one report over a folder of runs
```

Writes `iso29119.pdf` into the run folder, or `iso29119-suite.pdf` into the suite folder (every sub-folder with a `result.json`).
It is off unless asked for, and needs no organisation policy. Text is real text (selectable, searchable), rendered with
CoreGraphics and CoreText only. Two samples from saved runs are in [`docs/samples/iso29119/`](../samples/iso29119/).

**What it is, and is not.** The headings follow clause 7.4 (test completion report) and clause 8.11 (test incident report) of
ISO/IEC/IEEE 29119-3:2021 as listed in the standard's public table of contents (the VDE preview). Only that preview was
available, so the clause text itself was not used. Every page says *"Structured after ISO/IEC/IEEE 29119-3:2021 clauses 7.4 / 8.11; not a conformance claim"*, and
the product makes no conformance or certification claim. Whether an auditor accepts the document is for them to say.

**Contents.** A cover page, then the completion report with the headings 7.4.1 Overview, 7.4.2 Summary of testing performed, 7.4.3 Deviations from
planned testing, 7.4.4 Test completion evaluation, 7.4.5 Factors that blocked progress, 7.4.6 Test measures, 7.4.7 Residual risks,
7.4.8 Test deliverables, 7.4.9 Reusable test assets and 7.4.10 Lessons learned (the last two say "not recorded by the tool"). Then one
incident report per failed or blocked playbook run (status failed or error, or a blocked run; a skipped run that is not blocked is none),
with 8.11.1 Overview, 8.11.2 Timing information, 8.11.3 Originator, 8.11.4 Context, 8.11.5 Description of the incident, 8.11.6 severity,
8.11.7 priority, 8.11.8 Risk and 8.11.9 Status. A run with several failing scenarios is one incident that describes each of them. The description cites
evidence: the failing step, its deviation kind and message, the change classification, the frame (also shown reduced) and UI tree paths,
and any tool call with its redacted request and result.

**Severity and priority are derived by rule**, from the failing step's deviation kind and change classification (or the block reason).
They are the tool's proposal for the originator's assessment, not a human judgement or a business-impact rating:

| Recorded | Severity | Priority |
|---|---|---|
| `assertionFailed`, or change classified `regression` | Major | High |
| `appStopped` | Major | High |
| `appNotInFront` | Medium | Medium |
| `elementNotFound` / `unexpectedScreen`, classified as renamed, moved, inserted or removed step, branch (test upkeep) | Minor | Low |
| `elementNotFound` / `unexpectedScreen`, not classified | Medium | Medium |
| `actionFailed`, `timeout`, or an error with no deviation kind | Medium | Medium |
| `infrastructure` (device, model) | Minor | Medium |
| Blocked: `prerequisite` or `environment` | Medium | High |
| Blocked: `policy` | Minor | Medium |

With several failing scenarios the highest applies. Incident status is always "Open": no triage is recorded. Risk statements list only what the data shows
(steps not executed, open incidents, unreviewed memory changes, warnings) and say that business risk is not assessed.

**Nothing typed or secret is printed.** Quoted values in typing steps (`I enter "…" into the "…" field`) are replaced by `•••` in the PDF, a value typed
into a password-, secret-, token-, PIN- or similar field is also removed wherever it appears, environment entries named like a secret, token or password are left out,
and tool calls print only what the catalogue already redacted. Playbook paths are shown from `playbooks/` on, never as absolute paths.

**Manifest on the cover.** If the run folder holds a manifest (`manifest.signed.json`, or the unsigned `manifest.json`; for a report in `rerendered/` the sealed run's manifest one folder up), the cover is built from `ManifestVerifier`: the manifest's run id (a mismatch is flagged),
the signature key id, which listed files changed, are missing or are not in the manifest, and the verification result. It says "verified" only when the signature checks out against a
public key you supplied: one base64 raw Ed25519 key per line in the file named by `UNDERSTUDY_TRUSTED_KEYS`, plus (as for `understudy verify`) the public half of `UNDERSTUDY_SIGNING_KEY` on the machine that holds it. Without a key it says the signature was present but not checked.
A `iso29119.pdf` written into a sealed run folder after the manifest was made is listed as "not in the manifest"; `understudy report` writes into `rerendered/` for such runs.
