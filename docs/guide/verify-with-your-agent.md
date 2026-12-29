# Let your agent prove its work

A coding agent can write a feature in minutes. Finding out whether it works still waits for you: build, open the simulator, tap through it, and through everything next to it.
Lauren Tan, who made [pstack](https://github.com/cursor/plugins/tree/main/pstack), puts it like this:

> Verification is the slowest step in most agent work, because it's the step that usually waits on a human. Make the agent able to do it, and you stop being the bottleneck.
>
> — [pstack guide, "Verify and ship"](https://github.com/cursor/plugins/blob/main/pstack/docs/guide/06-verify-and-ship.md)

For mobile apps, that is what Understudy is for. The agent that changes the app also runs it, on a real simulator or emulator, and keeps the tests in step with it. You get evidence, not a promise.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/loop-dark.svg">
  <img src="../assets/loop-light.svg" width="100%" alt="The loop: the agent changes the app; affected finds the tests; run does them on a device; the agent amends, adds or deletes tests; prove makes sure a new test can fail; you get a report.">
</picture>

## Set it up

1. [Install](install.md) Understudy, and run this in your app's folder:

   ```bash
   understudy setup --app path/to/YourApp.app
   ```

   It puts the skills into the project (`.claude/skills`, `.agents/skills`) and the tools into Claude Code and Codex. Commit both, and the whole team's agents have them.

   In Claude Code you can also add just the skills as a plugin: `/plugin install understudy --marketplace mohamedsalahnassar/understudy`.
2. No tests yet? *"Explore com.example.app on iOS and propose tests."* [How that goes](explore-with-an-agent.md)
3. Work as usual: *"Rename Checkout to Place order, and allow at most five of a product."* The skill `understudy-verify` is written so that the agent takes it up by itself when it changes an app.
   To be sure, put this into `AGENTS.md` or `CLAUDE.md`:

   ```markdown
   Every change to the app is verified with the `understudy-verify` skill before you say it is done: run the affected playbooks on a
   simulator, keep them in step with the app, and list every check you changed.
   ```

## What the agent does

| Step | How |
|---|---|
| Runs today's tests first | So that an old failure isn't blamed on the change, or hidden by it |
| Finds what the change touches | `understudy affected`: tests that name a text you changed or cover a file you changed, files no test answers for, texts nobody checks |
| Runs them on the new build | `understudy run`, with a picture of every step |
| Decides about each failure | The app is wrong → fix the app. You asked for the change → amend the test. The feature is gone → delete it. Not clear → ask you |
| Covers what is new | One scenario for the way it should go, one for the refusal you mentioned |
| Proves the new tests | `understudy prove`, below |
| Reports | What passed, on which device, and **every check it added, changed or removed** |

## Why you can believe it

An agent that writes the code and the test can make both agree on something wrong. Three things stand against that:

1. **A test must be able to fail.** `prove` replays a test twice from a clean start without a model. Then it leaves out the last action. If the test still passes, its check proves nothing, and `prove` says so:

   ```
   ✗ proves nothing  Successful sign in
       passed 2 of 2 times without a model
       it passes even when "I enter "ada@example.com" into the "email" field" is left out, so its checks don't notice whether that worked
       look at: "I should see "Welcome"": it was already on the screen before the last action
   ```

   It also names, with their lines, the [checks in the middle](running.md#prove) that were true anyway.

   The proof belongs to the file as it was. After an edit, `affected` says *changed since it was proven*.
2. **Checks can't change quietly.** `affected` compares the playbooks with the main branch and prints each check that came or went. Put it in your pull request, and read those lines first.
3. **A failed check stays failed.** The program never bends one, and it is the program that judges, not the agent.

**What this doesn't do.** The rules about *when* a check may change are instructions to the agent, not a lock; that is why the changes are printed. `affected` matches texts and files, so it can
miss a test whose words didn't change. And `prove` shows that a test notices when its last action is missing, not that it checks the right thing. That stays your question.

How one real run went: [benchmarks](../benchmarks.md#an-agent-that-verifies-its-own-change).

## `affected` finds more if you tell it more

It matches on its own when a text in a playbook changes in the code. For the rest, name the code a playbook answers for:

```yaml
covers: [Sources/Checkout, "lib/cart/**"]
```

```bash
understudy affected                      # since the main branch
understudy affected --base release/2.4
understudy run $(understudy affected --paths) --policy offline
```

A change in logic often has no text to match: a new price rule changes `Total: $36.00`, but that text isn't in the code. When app code changed and no playbook names or covers any of it,
`affected` says that **the risk is unknown** and lists the playbooks tagged `@smoke`, or all of them when none has that tag. `--paths` prints those too, with a warning on the error output.
When only part of the change matches, it says so, and adds just those tagged `@smoke`. So it pays to tag a few short tests of what matters most.
Pictures and versions of dependencies don't count as app code.

## With pstack

pstack has skills that build and maintain a way for the agent to verify its work, and they look for a harness the project already has. Understudy can be that harness for a mobile app. When
`/create-verification-skill` asks how to verify, point it here:

```
Verify app changes with Understudy: `understudy affected`, then `understudy run <files> --policy offline`, then `understudy prove` for new or changed playbooks.
Rules for changing playbooks are in the skill understudy-verify. Exit code 1 means the app failed; 2 and 4 mean that nobody could judge.
```

We haven't tried the two together yet; [tell us](https://github.com/mohamedsalahnassar/understudy/discussions) how it goes. Understudy is an independent project, not connected with pstack, Cursor or Lauren Tan.
