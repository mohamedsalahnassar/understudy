# Checks on real devices

Unit tests don't touch a device. These checks do: they build the program and run real tests against real apps on an iOS simulator and an Android emulator. Run them before a release, and after a
change to a driver or the engine.

```bash
scripts/fetch-subjects.sh && scripts/boot-sim.sh            # the demo app, on a simulator
scripts/device-lock.sh scripts/acceptance.sh                # the core: A1 to A9
ONLY="A5 A6" scripts/device-lock.sh scripts/acceptance.sh   # only these
BACKEND=1 SAFETY=1 ORG=1 ANDROID=1 scripts/device-lock.sh scripts/acceptance.sh   # all but A10: about 11 minutes
```

The script stops at the first failure and writes everything to `build/acceptance.md`. For `ANDROID=1`, an emulator has to be running with `vendor/apps/wdio-android.apk` installed
(`WITH_ANDROID=1 scripts/fetch-subjects.sh` downloads it). `device-lock.sh` keeps two scripts from using the devices at the same time.

The main app is the [WebdriverIO native demo app](https://github.com/webdriverio/native-demo-app) (MIT). It is downloaded into `vendor/`, never committed. The backend and safety checks use **ShopFixture**, a small shop app
of our own (`fixtures/`).

| # | Check | Command | Pass condition |
|---|---|---|---|
| A1 | Release build | `swift build -c release` | the program starts |
| A2 | Unit tests | `swift test` | all green |
| A3 | Doctor | `understudy doctor` | exit 0 |
| A4 | Import | `understudy import cucumber vendor/appium-boilerplate/tests/features/login.feature --steps vendor/appium-boilerplate/tests/steps -o /tmp/draft/`, then the importer skill (`skills/understudy-import/SKILL.md`, run by a coding agent) turns the draft into `playbooks/wdio/login.feature.md` | the draft carries the step-definition context; the final playbook passes `understudy validate`; `IMPORT_REPORT.md` maps every upstream step |
| A5 | Run (authoring) | `understudy run playbooks/wdio/login.feature.md --policy local` | status passed on the iOS simulator; `report.html`, `junit.xml`, `ctrf.json` and per-step screenshots exist |
| A6 | Replay | same command again | passed, **modelCalls == 0**, memoryHits ≥ number of action steps |
| A7 | Real failure | `understudy run playbooks/wdio/login-wrong-message.feature.md` (expects text the app never shows) | only step 8, `I should see "Welcome back, tester!"`, fails, with deviation `assertionFailed`; not healed |
| A9 | Second flow | `understudy run playbooks/wdio/forms.feature.md` | passed, and the typed text is found in the app's echo (a text element), not in the input field |
| A10 | Cloud model (`FRONTIER=1`, uses your ChatGPT plan) | `understudy run playbooks/wdio-models/login-natural.feature.md --policy frontier --no-memory` (the phrasebook login needs no model) | passed, with model calls, all reported as codex |
| A11 | Prerequisite via tool fast path (`BACKEND=1`) | shop API running, ShopFixture installed; `understudy run playbooks/shop-backend/checkout.feature.md` | exit 0; `Plan:` is printed before step 1; `user.logged_in(role=retail)` met by `tool` (no UI login steps); the `[order-in-backend]` check passes with tool records; teardown `shop-api.cancel_order` ok |
| A12 | Backend regression (`BACKEND=1`) | same, `checkout-regression.feature.md` (API drops orders) | exit 1; the backend check fails as `assertionFailed`, change `regression`; no proposal |
| A13 | Backend down (`BACKEND=1`) | same, `checkout-backend-down.feature.md` (`get_order` answers 503) | exit 4; status `skipped`, `blocked.kind == environment`; no failed step |
| A14 | Android login (`ANDROID=1`) | `understudy run playbooks/wdio/login.feature.md --platform android --device <serial> --no-memory`, then again with memory | both runs exit 0; the first writes `report.html`, `junit.xml`, `ctrf.json`; the replay has **modelCalls == 0** and memoryHits ≥ number of action steps |
| A15 | Android CI regression (`ANDROID=1`) | `understudy run playbooks/wdio/login-wrong-message.feature.md --platform android --device <serial> --ci --json` | exit 1; only step 8, `I should see "Welcome back, tester!"`, fails, as `assertionFailed`; no proposal (not healed) |
| A16 | Guard, authored and replayed (`SAFETY=1`) | `guard/delete-account.feature.md`; `scripts/checks/pay-saved-card.feature.md` from a folder without rules, then from one that forbids the control, same memory | authored run exit 1 with a `denied` record and no violation in the simulator log; the unguarded tap is exit 0 and logs exactly one violation; the guarded replay is exit 1, 0 model calls, `denied`, no violation |
| A17 | Exploring ShopFixture (`SAFETY=1`) | `scripts/checks/check_explore.py`: a scripted client of `understudy mcp --explore` with the shop questionnaire, no model | a forbidden control is refused; an unapproved case is not written; the approved one becomes a playbook that passes from a clean start; the password is in no file; no violation logged |
| A18 | Allure and OpenTelemetry (`SAFETY=1`) | `run playbooks/shop-backend/checkout.feature.md --report allure,otel` | Allure result files parse and their attachments exist; every span, tool spans included, has the one trace id sent to the tools |
| A19 | Shared memory holds no secrets (`SAFETY=1`) | `guard/memory-secrets.feature.md` (session-token deep link, typed password), then `memory export` | exit 0; neither the password nor a `tok_…` token or `session?token` in any exported file |
| A20 | A locked policy refuses each loosening (`ORG=1`) | `scripts/org-checks.sh --only refuse` | the policy is lowered to offline; remote export, sync and pull request are refused |
| A21 | Signed evidence (`ORG=1`) | `scripts/org-checks.sh --only evidence` | a signed run verifies; one changed byte, a deleted audit record and a cut-off log are caught |
| A22 | Two people for a changed check (`ORG=1`) | `scripts/org-checks.sh --only twoperson` | one approval is not enough, and the author's doesn't count |
| A23 | Nothing leaves the Mac (`ORG=1`) | `scripts/zero-egress.sh` on two logins, in a macOS sandbox | no connection beyond this Mac; a planted one is denied |
| A24 | Stubs, control steps, a look inside, `prove` (`CONTROL=1`) | `understudy prove playbooks/shop-stubs/order-refused.feature.md`; with `ANDROID=1` also `order-refused-android` | exit 0: passes twice, and fails without its last action |
| A25 | Two devices (`PARALLEL=1`) | `understudy run playbooks/fixture/*.feature.md --parallel 2` with two booted simulators; `DEVICE` and `DEVICE2` name them | exit 0, both devices used |
| A26 | Planted bugs, by hand: about 15 minutes | `scripts/device-lock.sh scripts/planted-bugs.py --device <simulator>` | exit 0: every bug that a test looks at is caught at the expected step |

## More scripts

| | |
|---|---|
| `scripts/flake.sh <playbook> <N>` | Runs one playbook N times: how often it fails, and how long it takes |
| `scripts/ci-local.sh` | The backend example as a CI job would run it |
| `scripts/mcp-smoke.py` | Talks to `understudy mcp` as a coding agent does |
| `playbooks/wdio-interrupts/run.sh`, `playbooks/wdio-android/run.sh` | Pop-ups and permission prompts, on iOS and Android |
| `scripts/org-checks.sh --only inject` | A screen that tries to give the tester orders |
