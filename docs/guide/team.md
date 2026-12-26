# Working as a team: shared memory and pull requests

Two things leave your machine through git, and both are opt-in commands:

1. **Shared memory.** What passing runs taught (decision memory) and the screens the app has shown (App Map), so a teammate's first run replays instead of learning again.
2. **Pull requests for playbook changes.** The proposals a person accepted and the explored cases they approved, as edits on a new branch.

Nothing here calls a model, and nothing is pushed unless you run the command that says so.

## What is shared, and what never is

| Shared | Never shared |
|---|---|
| Remembered steps: the step, the target (identifier, label, role), the check, the day it was last used | Typed text that is not a `${name}` reference to playbook data |
| App Map screens (name, landmarks) and moves between them | Values behind `secret://` references, session tokens in deep links, passwords, bearer tokens |
| | Screenshots, run folders, proposals (a review is one person's decision), hit counters, retired or stale entries |

Every exported string goes through a scrubber: values you name with `--redact <value>` or `--redact-env NAME`, any environment variable whose name says token, password, secret, api key or credential, JWTs, `Bearer …`, `?token=` style query values, `user:password@` in URLs, and long opaque strings. A step that types something other than data references is skipped, not masked, because a masked replay would type the mask. The files are checked once more after writing; if a known secret value is still in one, the command stops and removes it. Import applies the same checks to what teammates sent, and skips files that do not pass.

## Commands

```sh
# Write one JSON file per entry to a folder (keys sorted, one `lastSeen` day per file, no other timestamps).
understudy memory export --to ../team-memory --redact-env SHOP_API_TOKEN

# Merge such a folder into your memory and App Map.
understudy memory import --from ../team-memory

# Export, commit to a branch, rebase, import, push: all in one.
understudy memory sync --repo git@example.com:acme/app-tests.git --branch understudy-memory
```

`sync` works in its own clone under `.understudy/team-sync/`, so the repository you name (it may be your own working copy) is never switched, reset or rebased: only the memory branch is created and pushed. That branch starts with no history from your code. Run it as often as you like; when nothing changed it makes no commit. With no memory yet it does nothing and says so.

### The merge rule

Two copies of the same entry (same playbook, platform, scenario, keyword, step and screen signature) merge by `lastSeen`: **the later day wins; on the same day the local one stays**. Entries only one side has are added. An entry you adopt gets zero hits and zero strikes, and its day is the one in the file, so after a sync both sides export the same bytes and git has nothing to merge. If two people changed the same file, the rebase keeps the shared copy, then the import applies this rule against your memory and the export writes the result back. Two people who learned the same step differently on the same day each keep their own; the shared branch holds whoever synced last.

## Pull requests for playbook changes

```sh
understudy proposals accept p-1a2b3c...          # as before
understudy review export --repo . --branch understudy/changes
understudy review export --repo . --branch understudy/changes --open-pr    # push and `gh pr create --draft`
```

`review export` takes every accepted proposal (oldest first) and every [explored case](explore-with-an-agent.md) that was approved in a finished review and passed its replay, leaving out what an earlier export has taken, and builds the branch in a temporary git worktree, so your checkout and uncommitted work stay as they are. One commit per item; the message names the run, the proposal, the step, before and after, and the evidence paths. The branch name must be new.

A proposal becomes an edit when its suggestion is mechanical and its step is found exactly once in its scenario:

- `change this step to: …` replaces the step,
- `add before this step: …` inserts a step,
- `remove this step` deletes it.

Everything else (a front-matter `requires`, "remove this step, or the steps up to…", a proposal that only changed remembered decisions) is listed under **Needs a manual edit** in the description and gets no commit. The playbook of an explored case keeps its path; a different file there is never overwritten. If nothing could be committed, no branch is left behind.

The description is plain Markdown: a summary, then per item the commit, before and after, the suggested edit and the evidence paths (paths into the project that ran the tests; screenshots are not committed). It is saved to `.understudy/review-export/<branch>.md`. With `--open-pr` the branch is pushed to `origin` and `gh pr create --draft --body-file …` runs inside the repository; without the flag nothing is pushed and `gh` is not called.
