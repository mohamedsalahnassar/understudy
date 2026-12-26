# Architecture

Understudy is one Swift command-line program. It has no daemon and no window. Helpers run on the simulator or emulator, and an optional model
server runs on `127.0.0.1`.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/inside-dark.svg">
  <img src="../assets/inside-light.svg" width="100%" alt="The parts of Understudy: a coding agent talks to it over MCP, you or CI over the command line. Inside: playbook reader, planner, stub server, engine, memory and App Map, prover and impact, results. It drives your app on an iOS simulator through simctl and an XCTest helper, and on an Android emulator through adb and a companion app. Two small models on the Mac serve free wording; cloud models are off unless asked for.">
</picture>

## From a file to a verdict

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/step-dark.svg">
  <img src="../assets/step-light.svg" width="100%" alt="The file is read; for each step the target is found on the live screen by memory, wording, a small model on the list, a small model on the picture, or a cloud model if allowed; the guard, the action, the wait, the evidence and the memory follow; checks look at the live screen or inside the app and are never bent.">
</picture>

What the parts do to one file, `playbooks/login.feature.md`:

```mermaid
sequenceDiagram
  participant C as understudy run
  participant P as PlaybookKit
  participant R as Runner (Engine)
  participant S as StepExecutor (Engine)
  participant D as DeviceKit
  participant M as Memory
  C->>P: text of the file
  P-->>C: header, scenarios, steps, or a mistake with its line
  C->>R: playbook, device, policy
  R->>R: fill in data and secrets, start stubs
  R->>D: launch the app, clean if `reset`
  R->>D: meet `requires`: cached, probe, tool, other playbook, App Map
  loop each step
    R->>S: "I tap "Log in""
    S->>D: read the screen's elements
    S->>M: known step on this screen?
    M-->>S: button "Log in", or nothing
    S->>S: else wording, else a model the policy allows
    S->>S: action guard
    S->>D: tap, then wait until the screen is still
    S-->>R: passed or failed, how it was found, picture, elements
  end
  R->>M: keep what worked, if the scenario passed
  R-->>C: result.json, reports, exit code
```

1. **Text to steps.** The YAML header becomes `PlaybookMeta`. The Markdown is Gherkin: headings are scenarios, list items are steps, tables are examples. `Background` steps go in front of each scenario and every example row becomes a scenario of its own.
2. **Step to intent.** `${name}` and `<column>` are filled in. `StepParser` reads the known wordings into an intent: tap, type into, scroll, check that X is seen. `3 times`, `until` and `if` are peeled off first (`ControlStep`), and the action inside goes the ordinary way.
   A step that ends in `[name]` is a typed check and goes to a tool, not to the screen.
3. **Intent to element.** The names in the step are compared with the identifiers, labels and values on the screen: exact, then without case, then loose. Exactly one must be left. Otherwise the next lane is asked.
4. **Element to action.** The guard says yes or no. The driver taps the place where the element is *now*, not where it was.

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
| `Engine` | Runs: lanes, memory, evidence, action guard, change classification, exploring; stub server, checks inside the app, `prove`, `affected` |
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
    proofs/                      which playbooks were proven, and the runs that showed it
    explore/<set>/               cases an agent proposed, and their review page
```

## Rules the code keeps

1. **A check is never healed**, and a changed action is marked for review, not accepted.
2. **Nothing leaves the Mac** under `offline` and `local`. Every path that could goes through one gate ([inventory](egress-inventory.md)).
3. **The guard is code, not a prompt.** A forbidden control is refused before the driver is called, whoever asked for it.
4. **Secrets stay out of files.** Values are masked in results, logs, reports and memory.
5. **Result files grow, they don't break.** New fields are optional, because people parse `result.json`.
