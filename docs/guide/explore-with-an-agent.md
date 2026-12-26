# Explore an app with your own agent

Your coding agent (Claude Code, Codex, …) uses your app on an iOS simulator or Android emulator, proposes test cases, you decide on a page which become
tests, and it writes those as playbooks that run **without a model**. You choose the agent and its model.

What is on the app's screens goes to the model behind your agent.

## What you do

1. **Once per Mac:** [install](install.md) Understudy.
2. **Once per project**, in its folder, with a simulator or emulator running:

   ```bash
   understudy setup --app /path/to/your.app
   ```

   It adds the skills and the tools to Claude Code and Codex, and asks whether the agent may look at your app's screens. Your yes is
   the consent to send them to the agent's model. The path is the build to test: a simulator `.app` or an `.apk`.
3. **Optional, and worth it:** `understudy discover init` asks which journeys matter, for a test account, and what must never be tapped.
4. Ask: *"Explore com.example.app on iOS and propose tests."*
5. **Review.** A page opens in your browser. Approve, reject, change steps or the expected result, comment, or add a case, then press
   **Done**. Every change is saved at once. The agent goes on by itself.
6. The playbooks are in `playbooks/explored/`. Run them like any other: `understudy run <file> --policy offline`.

If the agent stopped meanwhile: `understudy discover review` opens the page again. Then tell the agent to continue. The report is also a
file, `.understudy/explore/<set>/report.html`, which shows the cases but can't save.

## What is enforced, whatever the model does

| Rule | How |
|---|---|
| Only approved cases become playbooks | `write_playbook` refuses the others, and those approved before you pressed Done |
| What worked is what is tested | The agent acts in playbook steps, by the engine that runs the tests. A case takes over the steps that really worked since a clean start |
| A written test is proven | It is run from a clean start without a model; a failure is shown on the page |
| Weak checks are named | Code compares the screens: text that was there before, a search that hides nothing, today's date |
| Forbidden stays forbidden | The [action guard](discovery.md#the-action-guard), your "never do" and "out of scope" answers, no live sign-in, no payment details |
| Passwords stay hidden | The agent writes `${password}`; the value is typed by the tool and blacked out in pictures |
| A project or organisation that says "local" is not explored | `modelPolicy: local` or `offline`, or the org policy, refuses the tools |

**What is not enforced.** An agent with a terminal could drive the device around these tools. The skill forbids it, but that is an
instruction, not a lock. Where it matters, allow the agent only this server's tools. The page is served on this Mac only and needs the link's token.

## Limits

- Simulators and emulators. Real devices have not been tried.
- A control without any name can't be reached by a step. The agent reports it; the fix is an accessibility label in the app.
- It doesn't find everything: on [six apps it had never seen](../benchmarks.md#exploring-apps-it-had-never-seen) 22 of 36 asked journeys got a passing test, and one of the six apps
  couldn't be opened without an account. All 31 passing tests passed every repeat.
- A test may fail because the app is wrong. The agent says so on the review page and keeps the test.
- An app that needs an account needs a test account in the questionnaire.
- The usage counts against your agent's plan: those six apps took about 14 % of one 5-hour window of a Claude Pro plan.
