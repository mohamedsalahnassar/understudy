# When the app changes

A step that worked yesterday can fail today because the app has a bug, or because somebody renamed a button. Understudy
tells you which one it thinks it is, and it never turns a guess into your new baseline by itself.

## Two rules

1. **What counts as success never adapts.** A `Then` step passes only if what it says is on the screen. It is never carried
   out in another way, no new screen is tapped away in front of it, and it never waits for review. If the button "Login"
   becomes "Sign in" and a check says `I should see "Login"`, the run fails, also after you accepted the new name for the
   step that taps it.
2. **A different way of doing a step needs a person.** If a `When` step works only by using another control than the one
   memory knows, the run can pass, but the step is marked **pending review**, and memory keeps the old way until you accept
   the [proposal](#proposals).

## Kinds of change

The kind is in `change` of a step in `result.json` and in the `--json` output, and the command line prints it under the step.

| Kind | What was seen | Does the step pass? |
|---|---|---|
| `renamed` | The same control under a new label or id: one of the two is unchanged, or something new is exactly in its place | If a lane finds it: yes, pending review. Otherwise no, with a proposal |
| `moved` | The control is on the other side of its neighbours, or a look-alike has other texts around it | Yes. Pending review only for look-alikes |
| `insertedStep` | A screen that was not there before comes first | If one button clearly just goes on ("Continue", "Skip", "Not now"), the engine presses it: yes, pending review. A dialog, or a screen that asks you to accept something, is left alone: no |
| `removedStep` | The app is already on the screen of a later step | No, with a proposal |
| `branch` | The same step on another layout, such as an A/B variant | Yes, pending review. Accepting keeps both ways |
| `preconditionMissing` | The app asks to sign in, or shows a screen that a playbook with `provides` takes care of | No, with a proposal |
| `regression` | A check that has passed before fails, the step before had no effect, a control is gone from an otherwise unchanged screen or is disabled now, or the app shows an error | No |
| `unknown` | None of these | No. If a check has never passed in a recorded run, its failure is `unknown`, because the expectation may be wrong |

A failing check is always `regression` or `unknown`, also if a new screen is what hides the expected text. Read the message and
the screenshot. A step is only classified if memory knows how it worked before.

Rules decide first. `change.classifier` names the rule. Only if they say `unknown`, and only if the policy allows a judge, the
judge is asked two yes/no questions: is this a sign-in screen, and is this a screen to get past? Those calls count as model
calls. `change.confidence` is a fixed value per rule, not a measured probability.

## Proposals

A proposal is a file in `.understudy/proposals/` and an entry in `proposals` of `result.json`. It says what memory knew, what was
done or seen instead, which screenshots show it and, if the playbook should change too, the edit. Nobody edits your playbook
for you.

| You | Then |
|---|---|
| accept | The new way takes the place of the old one in memory. The next run uses it without a model and without a mark |
| reject | The step fails as long as that is the only way to do it |
| do nothing | If the scenario passed, later runs repeat the new way without a model, still marked pending review |

```sh
understudy proposals list
understudy proposals accept <id>
understudy proposals reject <id>
```

A proposal that only suggests a playbook edit changes nothing when you accept it. Make the edit.

## What this cannot see

- A control that changed its label *and* its id is only recognised if the rest of the screen is the same and one new control
  is in its place. Without a model the step then fails; accept the proposal to go on.
- If every variant of a step resolves by name, an A/B layout says nothing. That is fine: the step still works.
- The word lists for "goes on", "asks for a decision", "sign in" and error messages are English.
- A wrong control that a model picks, in a scenario whose checks don't notice, is marked pending review, not caught. Look at the
  screenshots before you accept.
