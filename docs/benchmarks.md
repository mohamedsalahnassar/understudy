# Benchmarks

What was measured, how, and what it does not show. Everything ran on **one Mac** (M1 Pro, 16 GB, macOS 27.3), on an iOS 27.3 simulator and
an Android 17 emulator. Your numbers will differ.

## Exploring apps it had never seen

A coding agent (Claude Sonnet 5.6 in Claude Code) got the [exploring skill](guide/explore-with-an-agent.md) and was asked for six user
journeys in each of six open-source apps. The apps were picked before the run, the code was frozen, and each app was explored once
(25 December 2026).

| App | Platform | Journeys that got a passing test |
|---|---|---|
| Time tracker | Android | 6 of 6 |
| Car expenses | Android | 6 of 6 |
| Recipes | Android | 5 of 6 |
| Recipes | iOS | 3 of 6 |
| Countdowns | iOS | 2 of 6 |
| Food diary, which demands an account that was not given | iOS | 0 of 6 |
| **All** | | **22 of 36** |

- **The tests hold.** The agent wrote 31 passing tests, nine of them beyond the journeys it was asked for. Each ran twice more from a clean start without a
  model: 62 of 62 passed. The eight that failed did so at the same step each time.
- **Failing tests are kept** when the app is wrong. Two of the eight showed real faults of the apps.
- **Cost:** 33 minutes for all six apps, and about 14 % of one 5-hour window of a Claude Pro plan ($3.91 at list prices).

**Why 14 journeys were missed:** six for the missing account, one because the app crashed, and seven because of faults in Understudy: long card names,
text fields of several lines on iOS, and two Android buttons lying on top of each other. Those are fixed and covered by tests, but **no new apps have been explored
since**, so the score stays as it was measured.

**Limits:** one run for each app, and one reviewer, who is the author.

## An agent that verifies its own change

Claude Sonnet 5.6 in Claude Code got our small shop app with its playbooks, and one ordinary request: rename the cart button, and allow at most five of
each product. Nobody mentioned tests (26 December 2026).

- It took up the skill `understudy-verify` by itself, ran the purchase test, changed the app, and ran it again.
- It amended the test that names the button, and wrote one for the limit: five are fine, the sixth is refused, the total stays at five. `prove` accepted it.
- Its report said what it had not run.
- **5 minutes 17 seconds, $0.45** at list prices, for everything, the code included.

**Limits:** one run, on our own demo app.

## Bugs put in on purpose

How often a right test passes says little. A test is there to fail when the app is wrong. So our own shop app was broken in 41 ways, one at a time, and the test that should notice ran on each (29 December 2026, iOS
simulator, no model). Which step has to notice was written down before the run. The unbroken app passed first.

| What was broken | Bugs | Caught, at the expected step |
|---|---|---|
| The app crashes: at the start, on a tap | 3 | 3 |
| A button or switch does nothing | 7 | 7 |
| A button or switch can't be tapped | 6 | 6 |
| The wrong screen or product opens, or one is skipped | 6 | 6 |
| A wrong price or total | 5 | 5 |
| A wrong, missing or opposite text | 6 | 6 |
| Something gets lost: a product, what is in the cart | 2 | 2 |
| A wrong password is accepted | 1 | 1 |
| Far too slow | 1 | 1 |
| **In what the tests look at** | **37** | **37** |
| **In what no check looks at**, such as a wrong total on the last page | 4 | **0** |

- **What it shows:** when a test checks something and the app gets it wrong, Understudy says so, and at the right step.
- **What it doesn't show:** that *your* tests check the right things. The last row is as important as the one above it: a test sees only what it is asked to look at.
- **We wrote the app, the bugs and the tests**, and all are simple. How many bugs are caught by tests that a coding agent wrote without knowing them has not been measured yet.
- Four of the 37 were first counted as caught for the wrong reason. The script had read the result of the login that ran before the test. The step was right in all four, also when they were run again.

Repeat it with `scripts/planted-bugs.py`, about 15 minutes.

## A login, first time and from memory

The [quickstart](guide/quickstart.md) login of the WebdriverIO demo app, without a simulator window (26 December 2026). The time includes starting the app,
about 4 seconds on iOS.

| | Time | Model calls |
|---|---|---|
| iOS, steps in free wording, first run | 23.4 s | 6 |
| iOS, the same, from memory | 11.4 s | 0 |
| Android, from memory | 7.0 s | 0 |

Repeat it with `scripts/flake.sh playbooks/wdio/login.feature.md 20`.

## Two simulators instead of one

The six playbooks in `playbooks/fixture` (sign in, buy, settings and so on, in our own small shop app), once each, without a model (26 December 2026):

| | Time |
|---|---|
| One simulator | 73 s |
| Two simulators, `--parallel 2` | 45 s |

It isn't twice as fast: each simulator starts a test helper first, and both share one processor.

## Picking the right element

One tap instruction on one screen; 19 targets on Apple's own iOS apps, one pass each. Times are medians.

| Model | From the element list | From the screenshot |
|---|---|---|
| Qwen3-VL-2B, 4-bit (default for the element list) | **17/19, 0.42 s** | 15/19, 1.28 s |
| MAI-UI-2B, 4-bit (default for screenshots) | 15/19, 0.45 s | **19/19, 1.21 s** |

On a set of 31 iOS and Android targets, ChatGPT through the Codex CLI got 31 of 31 both ways, at about 5 s a call.

**When the target isn't there.** Small models nearly always point at something, even when the right answer is "it's not on this screen". Understudy
asks a second question and compares names before it taps. On 23 steps whose target was missing, collected after the rules were fixed, it declined
all 23 (12 before the change).

## Judging free-form checks

`Then I should see "Welcome"` needs no model. A check in free wording ("a confirmation is shown") does. On 191 claims about 35 screens, half of them false:

| Judge | Right | False claims it let through |
|---|---|---|
| Claude Haiku 5.5, medium effort | 97.9 % | 0 of 90 |
| gpt-6-luna, low effort | 98.4 % | 2 of 90 |
| Local Qwen3-VL-2B alone | 89.0 % | 15 of 90 |
| **Local, as Understudy uses it** (needs evidence on the screen too) | 84.9 % | **5 of 88** |

The extra evidence makes the local judge stricter: it lets fewer false claims through and rejects more true ones (23 of 98), which fail with `could not
verify`. The last row counts only the claims that reached the judge. **Don't let a free-form check decide a release.** Quote the text you expect.

## Not measured

Physical devices, other Macs, other macOS versions, long suites, CI services, and accuracy on more than the apps above. If you measure
something, please [tell us](https://github.com/mohamedsalahnassar/understudy/discussions).
