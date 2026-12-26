# Import report: WebdriverIO native demo app

Made by applying [the importer skill](../../skills/understudy-import/SKILL.md) to the upstream suite.

| | |
|---|---|
| Suite | [webdriverio/appium-boilerplate](https://github.com/webdriverio/appium-boilerplate) (MIT), commit `993f1af009aba86f31beb26296b7bc40074eddbc` |
| App source used to confirm labels | [webdriverio/native-demo-app](https://github.com/webdriverio/native-demo-app) (MIT), commit `ad607e112547bbdb75f638d42cae5dd8963fcc5c`, version 2.2.0 |
| App ids | iOS `org.wdiodemoapp`, Android `com.wdiodemoapp` |
| Files read | `tests/features/{login,signup}.feature`, `tests/steps/login_and_signup_steps.ts`, `tests/screenobjects/{LoginScreen,FormsScreen,AppScreen}.ts`, `tests/screenobjects/components/{TabBar,NativeAlert,Picker}.ts`, `tests/specs/{app.login,app.forms}.spec.ts`; app: `LoginForm.tsx`, `FormComponents.tsx`, `Button.tsx`, `CustomBottomTabBar.tsx` |

**Verification status:** every playbook passes `validate` and parses with both our parser and Cucumber's reference
Markdown-with-Gherkin parser. **They have not been run on a device as part of the import**, so no line below claims
a pass.

**What the iOS accessibility tree exposes** (read from trees captured on an iPhone simulator during the device
work): `input-email`, `input-password`, `text-input` and `switch` keep their identifiers. The `button-*` testIDs and
the identifiers on static texts (`input-text-result`, `switch-text`) do **not** appear, because those views are not
accessibility elements. The playbooks therefore name buttons and texts by their visible text, matched exactly. The
sign-up form was not among the captured screens: its labels come from the app source.

## `login.feature` → `login.feature.md`

| Upstream step | Playbook steps | Status |
|---|---|---|
| Given I am on the login tab | the app is launched · I tap the "Login" tab · I should see "Login / Sign up Form" | full |
| When I enter valid login credentials | enter `${email}` into "input-email" · enter `${password}` into "input-password" · I tap "LOGIN" | full, except the tap that re-selects the login form: it is already selected after launch, and its text `Login` is also the tab's label |
| Then I should see a Success alert | I should see "Success" | full |
| And the alert should be closed when I click on OK | I tap "OK" · I should not see "You are logged in!" | full |

## `signup.feature` → `signup.feature.md`

| Upstream step | Playbook steps | Status |
|---|---|---|
| Given I am on the signup tab | the app is launched · I tap the "Login" tab · I should see "Login / Sign up Form" | full (the upstream step also opens the Login tab; the form is chosen in the next step) |
| When I enter valid signup credentials | I tap "Sign up" · email · password · repeat password · I tap "SIGN UP" | full |
| Then I should see a Signed Up alert | I should see "Signed Up" | full |
| And the alert should be closed when I click on OK | I tap "OK" · I should not see "You successfully signed up!" | full |

`tests/specs/app.login.spec.ts` covers the same two flows and needs no extra playbook.

## `app.forms.spec.ts` → `forms.feature.md`, `forms-buttons.feature.md`

| Upstream test | Playbook scenario | Status |
|---|---|---|
| should be able type in the input and validate the text | forms · Type in the input and validate the text | **partial, weakened**: upstream checks the echo element `input-text-result`. It has no identifier on iOS, so the step is `I should see "${typed}"`, which the field's own value also satisfies |
| should be able turn on and off the switch | forms · Turn the switch on and off | full in effect: the state is checked through the text under the switch, which changes with it, not the switch's own value (`0`/`1` on iOS, `false`/`true` on Android) |
| should be able select a value from the select element | none | **not expressed**: native picker wheels are outside the phrasebook |
| should be able to open the alert and close it with all 3 buttons | forms-buttons · The alert closes with each of its three buttons | full |
| should be able to determine that the inactive button is inactive | forms-buttons · The inactive button does nothing | full |

`forms-buttons.feature.md` is tagged `@extended`: the buttons sit low on the Forms screen and may need a scroll on
small devices, which only a run can show.

## Changes to what is checked

- **Added:** a screen check after opening a tab ("Login / Sign up Form", "Form components"), replacing the page
  objects' `waitForIsShown`.
- **Added:** after closing an alert, the check names the alert's message, replacing `waitForIsShown(false)`.
- **Weakened:** the input echo check (above). **Dropped:** the picker test.
- **Negative check:** `login-wrong-message.feature.md` is not from upstream. It expects "Welcome back, tester!",
  which the app never shows, and must fail with `assertionFailed` (acceptance check A7).

## Written by hand, not imported

- `long-journey.feature.md` (iOS only) chains the flows above in one scenario without a restart, plus a rejected short password, the
  dropdown and the Swipe screen. It maps to no single upstream test.

## Mechanics left to the runtime

`waitForTabBarShown`, `scrollIntoView`, the 11 s alert timeout, and the keyboard dismissal by tapping outside (kept
as a hint in each playbook's notes).

## Secrets

`test@webdriver.io` / `Test1234!` are the public demo credentials written in the upstream tests. They are kept as
literals in `data` and flagged with a comment. For a real app they must be `secret:` refs.
