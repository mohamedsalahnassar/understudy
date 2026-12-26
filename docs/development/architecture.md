# Architecture

Understudy is one Swift command-line program. It has no daemon and no window. Helpers run on the simulator or emulator, and an optional model
server runs on `127.0.0.1`.

```mermaid
flowchart LR
  subgraph people [Who starts it]
    A[Coding agent<br/>with the skills]
    P[You, or CI]
  end
  A -- MCP over stdio --> U
  P -- command line --> U
  subgraph mac [Your Mac]
    U[understudy]
    U --> E[Engine]
    E --> D[DeviceKit]
    E --> M[ModelKit]
    E --> R[ReportKit]
    E <--> F[(.understudy/<br/>memory, runs)]
    M -.local policy.-> S[Model server<br/>127.0.0.1]
  end
  D -- simctl + XCTest helper --> I[iOS simulator]
  D -- adb + companion app --> N[Android emulator]
  M -.only if you allow it.-> C[Codex or Claude CLI]
```

## How a step is carried out

Each step takes the first lane that can settle it. The report shows which one it was.

```mermaid
flowchart TD
  S[Step] --> L0{In memory, and<br/>target on screen?}
  L0 -- yes --> ACT[Do it]
  L0 -- no --> H{Known wording,<br/>one matching element?}
  H -- yes --> ACT
  H -- no --> T{Small model picks<br/>from the element list}
  T -- found --> ACT
  T -- none --> V{Vision model points<br/>at the screenshot}
  V -- found --> ACT
  V -- none --> FAIL[Step fails]
  ACT --> G{Action guard}
  G -- forbidden --> FAIL
  G -- allowed --> SET[Wait until the screen is still,<br/>save evidence, remember]
```

| Lane | | Model |
|---|---|---|
| `L0` | Memory: playbook + scenario + step + screen → a locator by name or id, never by position | none |
| `L0h` | Pattern matching of [common wording](../../skills/understudy-import/references/step-phrasebook.md) against names and ids | none |
| `L1` | A text model picks from the list of elements | local, or Codex |
| `L2` | A vision model points at the screenshot | local, or Codex |
| `L3` | A judge, for checks in free wording only | local, Codex or Claude |

The policy caps the lanes: `offline` allows `L0` and `L0h`; `local` adds the models on the Mac; `auto` and `frontier` add the cloud. **A check is never healed.**
If the app doesn't show what a `Then` step asks for, the step fails.

## Modules

One Swift target each, see [`Package.swift`](../../Package.swift).

| Target | Owns |
|---|---|
| `UnderstudyCore` | The shared types and protocols (`Contracts.swift`), the run request (`RunAPI.swift`), the generated `Brand` |
| `PlaybookKit` | Parser and writer for playbooks and `.feature` files, importers (Cucumber, WebdriverIO/Appium, Maestro, XCUITest), prerequisites |
| `DeviceKit` | Devices, drivers and the settle detector: [how they work](drivers.md) |
| `ModelKit` | The pattern matcher, the client of the model server, the Codex and Claude CLIs: [how they work](models.md) |
| `ToolKit` | Tools a playbook may call: scripts, OpenAPI operations, MCP servers; their policy and secrets |
| `GovernanceKit` | Org policy, egress gate, audit log, signed manifests, roles |
| `ReportKit`, `DesignSystem` | HTML, JUnit, CTRF, Markdown, Allure, OpenTelemetry, PDF; the review page |
| `Engine` | Runs: lanes, memory, evidence, action guard, change classification, exploring |
| `UnderstudyMCP` | The tools offered to coding agents |
| `UnderstudyCLI` | The `understudy` command |

Outside Swift: `sidecar/` (the Python model server), `companion/ios` (XCTest helper), `companion/android` (accessibility service), `skills/` (instructions for coding
agents).

## Files in a project

```
<project>/
  playbooks/**/*.feature.md      the tests, in git
  .suite/                        optional: tools, prerequisites, questionnaire, roles; in git
  .understudy/                   not in git
    memory/<playbook>.json       how each step was done; can be deleted at any time
    runs/<run>/                  result.json, report.html, junit.xml, ctrf.json, steps/*.png, steps/*.json
    explore/<set>/               cases an agent proposed, and their review page
```

## Rules the code keeps

1. **A check is never healed**, and a changed action is marked for review, not accepted.
2. **Nothing leaves the Mac** under `offline` and `local`. Every path that could goes through one gate ([inventory](egress-inventory.md)).
3. **The guard is code, not a prompt.** A forbidden control is refused before the driver is called, whoever asked for it.
4. **Secrets stay out of files.** Values are masked in results, logs, reports and memory.
5. **Result files grow, they don't break.** New fields are optional, because people parse `result.json`.
