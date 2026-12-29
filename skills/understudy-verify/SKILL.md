---
name: understudy-verify
description: Verify a change to a mobile app by running its UI tests (`.feature.md` playbooks) on a simulator or emulator, and keep those tests in step with the app - add a case for new behaviour, amend steps the change made outdated, delete tests of what was removed. Use whenever you add, change, fix or remove a feature, screen, text or flow in an iOS or Android app in a project that has playbooks or Understudy, before you say the work is done, and when asked to verify, prove or check that an app change works.
---

# Verify an app change, and keep its tests true

You changed an app, or are about to. The work is done when a run on a device shows that it does what was asked **and** the
playbooks describe the app as it now is. "It compiles" and "it should work" are not results.

A playbook is a test a person can read: steps in plain language, then checks. The program does the steps on a real simulator or
emulator. How playbooks work, and how to write a step it understands: [references/playbooks-in-short.md](references/playbooks-in-short.md).
Read it before you edit one.

Use the tools of the `understudy` MCP server, or the same commands in the terminal. If neither is there, tell the user to run
`understudy setup` and stop.

| | MCP tool | Command |
|---|---|---|
| Which tests does my change touch? | `affected_playbooks` | `understudy affected` |
| Run | `run_playbook` | `understudy run <files> --policy offline` |
| Is this test worth trusting? | `prove_playbook` | `understudy prove <files>` |
| Is the file well-formed? | `validate_playbook` | `understudy validate <files>` |

## 1. Before you change the code

1. Say in one or two sentences what the user should see differently afterwards. **That is where your expectations come from: from the
   request, never from the code you are about to write.** If the request leaves it open, ask.
2. Find the playbooks of that part of the app (`list_playbooks`, or search for the screen's texts) and read them. They tell you what must
   stay true.
3. Run them on the unchanged app, built from the code as it is now. One that already fails is not your doing: tell the user, and don't count it against your change later.

No simulator or emulator, or the app can't be built? Say so now. Don't replace the run with reading.

## 2. Change the app

Build it and put the **new** build on the device. Most "strange" results are the old build still running. With `UNDERSTUDY_APP_UNDER_TEST` set to
the new `.app` or `.apk` (the project's `.mcp.json` may do so already), a playbook with `reset` installs that build itself. For the others, install it
first: `xcrun simctl install <device> <app>` or `adb install -r <apk>`.

Give new controls an accessibility name. Without one, neither the test nor a blind person can use them.

## 3. Find out what the change touches

Run `affected`. It compares your work with the main branch:

- **Affected**: playbooks that name a text you removed or added, or that say they cover a file you changed (`covers:`). *Likely to fail* steps
  name something that is gone.
- **No playbook answers for it**: files you changed that nothing tests.
- **The risk, or part of it, is unknown**: app code changed and no playbook matches any of it, for example a changed rule or calculation. That is not "nothing
  to test". Run the playbooks it lists: those tagged `@smoke`, or all of them if nothing matched. If it lists none, think of what else could break. Over MCP this is `fallback`.
- **New texts no playbook names**: probably new behaviour without a test.

It matches texts and files. It doesn't know what your change *means*, so add the playbooks you know pass through that screen on their
way elsewhere.

## 4. Run them, and decide for each

A failure is news about the app until you have shown otherwise. Look at the picture of the failed step.

| What you see | Do |
|---|---|
| The app does something the request didn't ask for | **Fix the app.** Leave the playbook |
| The request changed this: another name, order, extra step, new rule | **Amend** only those steps |
| The feature was removed at the user's request | **Delete** the scenario; the file, when nothing is left in it |
| The request added something a user can do or see | **Add** a scenario |
| Exit code 2 or 4, `error` or `skipped` | Nobody judged the app. Fix the device or the prerequisite and run again |
| You can't tell which | **Ask**, with the picture and the two explanations |

**The rule that makes this worth anything: never remove, weaken or reword a check, or change what it expects, because a run failed.** Do it only
because the request changed that behaviour, and be able to quote the words that say so. If you can't, the app is wrong, or you ask.

Also not allowed: `@skip`-ing, deleting a scenario to replace it with an easier one, a longer wait instead of the cause, `I should see` with a text that
was there all along, stubs for the very thing under test.

### Amend

Change as little as possible. Keep the `id`: what was learned hangs on it. If a shared step changed in many playbooks (a new step at sign-in),
change it in each, and say so once.

### Add

First see if a step and a check in an existing scenario would do. A new scenario is for a new thing a user can achieve, or a way it can go wrong:

- the way it should go, ending in a check of what **the last action caused**;
- the refusal, limit or failure the request mentions. When only the server can cause it, let the
  [stub server](references/playbooks-in-short.md#a-server-that-does-what-you-say) do it;
- that it lasts, if it should: open the app again and look.

Put it next to its relatives, and name the code it answers for: `covers: [Sources/Checkout, lib/cart/**]`.
Don't write a test for what a unit test does better (a calculation, a parser), and don't aim for a number of tests.

### Delete

Only when the feature is gone, not hidden or moved. Search the other playbooks for steps that passed through it.

## 5. Prove what you wrote

`prove` every playbook you added or whose checks you changed. It replays the test twice from a clean start without a model, then once more **with the last
action left out**. If it still passes then, its checks don't notice anything, and it says so. Make the check name what the action
causes, and prove it again. It also lists checks in the middle that were true already before the steps in front of them. Improve those too, unless they
are meant that way, and look at the spelling of a text that no screen showed. Don't report a test as done that isn't proven, or say plainly why it can't be.

Then run all affected playbooks once more, on the final build. On both platforms, if the app has both and the change does too.

## 6. Report

Short, and with nothing smoothed over:

```
Verified on iPhone 17, iOS 27.3, build of <commit>: 5 of 5 affected playbooks pass.

| Playbook | What I did | Why |
|---|---|---|
| checkout | amended: "Pay" is now "Place order" | you asked for the new name |
| checkout-voucher | added, proven | vouchers are new |
| wishlist | deleted | you removed the wishlist |

Checks that changed: - I should see "Pay"   + I should see "Place order"
Not verified: Android (no emulator here). Report: <path>
```

List **every** check that was removed or changed; `affected` prints them. The user must be able to disagree without reading the diff.
Never say "verified" about something no run has shown.
