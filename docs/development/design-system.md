# Look of the reports

One file, `design/tokens.json`, sets the colours, type and spacing of the HTML reports and the review page.

## Principles

1. **A developer tool.** Dense but readable, system fonts.
2. **Colour carries meaning.** Status colours and lane colours are the only saturated colours. There is one
   accent, used for the primary action, links, selection and focus.
3. **Never colour alone.** Every status has a shape and a word: check in a circle (passed), cross in an octagon
   (failed), exclamation in a triangle (error), bar in a ring (skipped), half disc (running). Pass is a bluish
   green and fail a vermilion, which stay apart for most colour-vision deficiencies.
4. **Monospace for what the machine reads or measures:** step text, paths, lanes, timings. Numbers that line up
   use tabular digits.
5. **Contrast is enforced.** `scripts/gen-design.py` fails if a listed text/background pair drops below WCAG AA
   (7:1 for body text). Add new pairs to `contrast.pairs` in the tokens file.
6. **No decoration:** no gradients, glows, gradient text, emoji labels or nested cards.

## Change the look

```sh
$EDITOR design/tokens.json        # colours, type, spacing, radius, elevation, motion, lane and status names
scripts/gen-design.py             # writes the Swift file and the table below
```

Then build again. `WRITE_REPORT_SAMPLE=1 swift test --filter SampleReportTests` writes a sample report to look at. New reports pick the new look up; reports already written keep theirs, because the CSS is
copied into each file.

| File | Edit by hand? |
|---|---|
| `design/tokens.json` | Yes |
| `design/components.css` (HTML components, tokens only, literal colours rejected) | Yes |
| `Sources/DesignSystem/Tokens.generated.swift` | No, generated |

`scripts/gen-design.py --check` exits 1 when a generated file is stale (suitable for CI).

The CSS is also compiled into `DSCSS.tokens` / `DSCSS.components`, so `ReportKit` never has to find a resource
bundle at run time.

## Components

Classes in `design/components.css`, used by `Sources/ReportKit/HTMLReport.swift` and `CaseReviewPage.swift`.

| Class | What it is |
|---|---|
| `ds-status ds-status--passed` | Shape, word and colour of a status |
| `ds-lane ds-lane--L1` | How a step was carried out, with a tooltip |
| `rp-steps` | The table of steps |
| `ds-card` | Surface with a hairline border. Never nested. |
| `ds-metrics`, `ds-metric` | A row of labelled numbers |
| `ds-button`, `ds-empty` | Button; what to do when there is nothing to show |

## Reports

`ReportWriter.write(result, runDir:)` writes into the run directory:

| File | Contents |
|---|---|
| `report.html` | Self-contained page, no script. Zip it with `steps/` to share. |
| `junit.xml` | One testsuite per playbook, one testcase per scenario. |
| `ctrf.json` | [Common Test Report Format](https://ctrf.io). Lanes and model calls are under `extra`. A scenario with status `error` counts as `failed` (with `rawStatus: "error"`), so a gate on `summary.failed` can't miss it. |
| `summary.md` | Short Markdown for CI job summaries and PR comments. |

Environment keys containing `secret`, `token` or `password` are left out of every file. Masking secret *values*
in step text and messages is the engine's job.

## Tokens

<!-- tokens:start -->
| Colour | Light | Dark | Used for |
|---|---|---|---|
| `background` | `#F4F5F7` | `#15171A` | Window / page background |
| `surface` | `#FFFFFF` | `#1C1F23` | Panels, tables, cards |
| `surfaceRaised` | `#ECEEF1` | `#262A2F` | Headers, toolbars, hover, popovers |
| `border` | `#D6DAE0` | `#353A42` | Hairlines and outlines |
| `text` | `#181B20` | `#E7EAEE` | Primary text |
| `textMuted` | `#535B67` | `#A0A8B4` | Secondary text, labels |
| `accent` | `#1F5C99` | `#78B0E8` | Primary action, selection, links, focus |
| `accentText` | `#FFFFFF` | `#0B1724` | Text on accent |
| `pass` | `#0A6E51` | `#4FCB9C` | Passed (bluish green) |
| `fail` | `#B32D1A` | `#FF8670` | Failed (vermilion) |
| `warn` | `#805300` | `#E6B455` | Error / infrastructure problem, warnings |
| `skipped` | `#565E6A` | `#A3ABB6` | Skipped, not run |
| `running` | `#14628F` | `#62BDF0` | In progress |

| Lane | Name | Light | Dark | Meaning |
|---|---|---|---|---|
| `L0` | Memory | `#44546A` | `#AEBED4` | Replayed from decision memory. No model call. |
| `L0h` | Heuristic | `#0A6478` | `#5FCBDD` | Deterministic label and identifier matching. No model call. |
| `L1` | Tree | `#2B50AE` | `#95B1FF` | A text model chose the action from the accessibility tree. |
| `L2` | Vision | `#5F3E9E` | `#C4A8F5` | A vision model located the target on the screenshot. |
| `L3` | Judge | `#8C3270` | `#EC9DD1` | A model judged an assertion the deterministic check could not settle. |
| `L4` | Planner | `#7C4420` | `#E4A97F` | Multi-step reasoning by a planning model. |

| Type | Size / line (pt) | Weight | Family |
|---|---|---|---|
| `caption` | 11 / 14 | regular | SF Pro |
| `label` | 12 / 16 | medium | SF Pro |
| `body` | 13 / 18 | regular | SF Pro |
| `headline` | 15 / 20 | semibold | SF Pro |
| `title` | 20 / 26 | semibold | SF Pro |
| `metric` | 24 / 28 | semibold | SF Pro |
| `mono` | 12 / 18 | regular | SF Mono |
| `monoSmall` | 11 / 14 | medium | SF Mono |

- Spacing (4-pt grid): 4, 8, 12, 16, 20, 24, 32, 40, 48
- Radius: sm 4, md 6, lg 10, pill 999
- Elevation: raised (y 1, blur 2), overlay (y 8, blur 24)
- Motion: fast 120 ms, base 180 ms, slow 260 ms; reduced motion turns it off
<!-- tokens:end -->
