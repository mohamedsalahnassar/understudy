# Gherkin conformance

Measured on 2026-12-20 against [cucumber/gherkin](https://github.com/cucumber/gherkin) commit `e68018c`
(`testdata/`), with `swift test --filter PlaybookKitTests`. The suite is skipped when `vendor/gherkin` is absent:

```bash
git clone --depth 1 https://github.com/cucumber/gherkin vendor/gherkin
```

| Check | Result |
|---|---|
| `good/*.feature` (classic): compiled scenarios equal the reference pickles | **53 / 53** (204 scenarios, 689 steps) |
| `good/*.feature.md` (Markdown): same | **5 / 5** (11 scenarios, 12 steps) |
| `bad/*.feature`: rejected | **12 / 12** |
| `.feature` → `.feature.md` → `.feature` keeps the compiled scenarios | **48 / 48** (the good files that have scenarios) |

**What "equal" covers:** scenario count and order, names, tags (inherited), step texts after Background and Outline
expansion, data tables and doc string contents. Scenario and step-argument substitution of `<placeholders>` included.

**What is not compared:** the AST itself (node ids, columns), descriptions, comments, doc string media types, and
error messages. Our parser stops at the first error; the reference collects several.

The Markdown sample is small (5 files). As an extra check, the playbooks in `playbooks/wdio/` and two importer drafts
were parsed with the reference JavaScript parser (`@cucumber/gherkin` 43.1.2, front-matter blanked) on 2026-12-20:
all parsed, with the expected scenarios and steps and no stray doc strings. That check is manual, not in CI.

## Not supported

- `PlaybookStep` carries no doc string media type (the converters keep it).
- Cucumber Messages output.
- A playbook must have a Feature; an empty or comment-only file is an error rather than an empty document.

## Deliberate differences in Markdown

The reference matcher treats unknown lines as blank but still reacts to some constructs inside prose. We are more
forgiving, so these read differently in other tools:

| Construct | Here | Reference parser |
|---|---|---|
| `<!-- … -->` | ignored, including steps inside | lines inside are matched as Gherkin |
| A line with a backticked `@tag` among other words | prose | a tag line |
| Fenced block that follows no step | prose | parse error before the first step |
| Second doc string on one step | ignored | parse error |
| Indented table that follows no step or `Examples:` | prose | parse error |
| Other heading (`### Details`) between a step and a table or fence | ends the step's arguments | ignored |
| Table separator row | every non-empty cell is `---` | any cell is `---` |
| `## Notes for the agent` | removed before parsing | parsed like the rest |
| `language` | front-matter key | caller option |

To stay portable, keep tags on their own line and keep commented-out steps and code out of playbooks, or inside
blockquotes.
