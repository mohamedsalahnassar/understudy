# Import report: WebdriverIO demo app specs

| | |
|---|---|
| Source | <https://github.com/webdriverio/appium-boilerplate> at `993f1af009aba86f31beb26296b7bc40074eddbc` (MIT) |
| Files imported | `tests/specs/app.login.spec.ts`, `tests/specs/app.forms.spec.ts` |
| Also read | the page objects they use; the app's source `webdriverio/native-demo-app` at `ad607e112547bbdb75f638d42cae5dd8963fcc5c` (MIT) |
| Draft | `understudy import wdio vendor/appium-boilerplate/tests/specs --ios org.wdiodemoapp --app-source vendor/native-demo-app/src` |
| Platform | iOS only: the switch value and the dropdown differ on Android |

The drafts were then refined by hand. "Draft" says what the importer had made of the step.

## `app.login.spec.ts` → `app.login.feature.md`

| Line | Upstream step | Playbook steps | Status | Draft |
|---|---|---|---|---|
| – | (session start) | the app is launched | full | same |
| 7 | `TabBar.waitForTabBarShown()` | I should see "Home" | full | same |
| 8 | `TabBar.openLogin()` | I tap the "Login" tab | full | same |
| 9 | `LoginScreen.waitForIsShown(true)` | I should see "Login / Sign up Form" | full: the title replaces the screen's id, which iOS does not expose | `I should be on the "Login-screen" screen` |
| 14 | `LoginScreen.tapOnLoginContainerButton()` | none | **not expressed**: the login form is already selected after a launch, and `Login` is also the tab's label | `I tap "Login"` |
| 16 | `LoginScreen.submitLoginForm(…)` | enter `${email}` · enter `${password}` · I tap "LOGIN" | full | same |
| 18 | `NativeAlert.waitForIsShown()` | none | full: covered by the next check | same |
| 19 | `expect(NativeAlert.text()).toContain('Success')` | I should see "Success" | full | same |
| 22 | `NativeAlert.topOnButtonWithText('OK')` | I tap "OK" | full | same |
| 23 | `NativeAlert.waitForIsShown(false)` | I should not see "Success" | full: the alert is named by its text | same |
| 28 | `LoginScreen.tapOnSignUpContainerButton()` | I tap "Sign up" | full | same |
| 30 | `LoginScreen.submitSignUpForm(…)` | enter `${email}` · enter `${password}` · repeat `${password}` · I tap "SIGN UP" | full | same |
| 32 | `NativeAlert.waitForIsShown()` | none | full: covered by the next check | same |
| 33 | `expect(NativeAlert.text()).toContain('Signed Up')` | I should see "Signed Up" | full | same |
| 36 | `NativeAlert.topOnButtonWithText('OK')` | I tap "OK" | full | same |
| 37 | `NativeAlert.waitForIsShown(false)` | I should not see "Signed Up" | full | same |

## `app.forms.spec.ts` → `app.forms.feature.md`

| Line | Upstream step | Playbook steps | Status | Draft |
|---|---|---|---|---|
| 8 | `TabBar.waitForTabBarShown()` | the app is launched · I should see "Home" | full | same |
| 9 | `TabBar.openForms()` | I tap the "Forms" tab | full | same |
| 10 | `FormScreen.waitForIsShown(true)` | I should see "Form components" | full: the title replaces the screen's id | `I should be on the "Forms-screen" screen` |
| 14–16 | `FormScreen.input.setValue(text)` | enter `${typed}` into "text-input" | full | same, text written out |
| 17 | `expect(FormScreen.inputTextResult).toHaveText(…)` | I should see `${typed}` | full in effect: the echo has no id on iOS, and text inside an input field does not satisfy this check | checks the id `input-text-result` |
| 27 | close the keyboard if it is shown | none | full: each scenario starts the app again | same |
| 44 | `expect(FormScreen.isSwitchActive()).toEqual(false)` | the "switch" should be "0" | full | same |
| 46–47 | `tapOnSwitch()`, active | I tap "switch" · the "switch" should be "1" | full | same |
| 49–50 | `tapOnSwitch()`, not active | I tap "switch" · the "switch" should be "0" | full | same |
| 58–59 | open the dropdown, `Picker.selectValue(valueOne)` | I tap `${dropdownArrow}` · I scroll down ×3 · I tap "Done" | **partial**: the row is reached by counting, not by name; the next check names the value | TODO: wheel selector |
| 60 | `expect(getDropDownText()).toContain(valueOne)` | the "text_input" field should contain "This app is awesome" | full | TODO: class chain |
| 62–63 | `Picker.selectValue(valueTwo)` | I tap `${dropdownArrow}` · I scroll up ×2 · I tap "Done" | **partial**, as above | TODO: wheel selector |
| 64 | `expect(getDropDownText()).toContain(valueTwo)` | … should contain "webdriver.io is awesome" | full | TODO: class chain |
| 66–67 | `Picker.selectValue(valueThree)` | I tap `${dropdownArrow}` · I scroll down · I tap "Done" | **partial**, as above | TODO: wheel selector |
| 68 | `expect(getDropDownText()).toContain(valueThree)` | … should contain "Appium is awesome" | full | TODO: class chain |
| 73, 104 | `scrollIntoView(…)` | none | full on the tested phone, where both buttons fit; see the notes in the playbook | same |
| 77–79 | open the alert, check its text | I tap "Active" · I should see "This button is" | full | same |
| 88–89 | "Ask me later", alert gone | I tap "Ask me later" · I should not see "This button is" | full | same |
| 90–93 | open again, "Cancel", alert gone | I tap "Active" · I should see … · I tap "Cancel" · I should not see … | full | same, TODO to confirm the alert |
| 94–97 | open again, "OK", alert gone | I tap "Active" · I should see … · I tap "OK" · I should not see … | full | same, TODO to confirm the alert |
| 111 | `NativeAlert.waitForIsShown(false)` | I should not see "This button is" | **partial**: upstream means any alert, the step means this one | TODO: name the alert's text |
| 112–114 | `tapOnInActiveButton()`, `pause(1000)` | I tap "Inactive" · I wait 1 second | full | same |
| 116 | `NativeAlert.waitForIsShown(false)` | I should not see "This button is" | **partial**, as line 111 | TODO: name the alert's text |

## Changes to what is checked

- **Added:** none.
- **Weakened:** the two "no alert" checks around the inactive button name one alert instead of any.
- **Dropped:** no check. One tap is dropped (login, line 14).
- **Different set-up:** `reset: perScenario` starts the app again for each forms scenario. Upstream keeps it open.

## Secrets and flagged literals

The password is the demo app's public one, hard-coded upstream. It is kept as a literal with a `FLAGGED` comment. The
importer itself had written `secret:app-login-password`.

## Verified by running

On 2026-12-20, iPhone 17 simulator (iOS 27.3), `--policy offline --no-memory --no-record`, 0 model calls:

| Playbook | Result | Run |
|---|---|---|
| `app.login.feature.md` | passed, 2/2 scenarios, 22 steps, 19.7 s | `20261220-095946-wdio-spec-login` |
| `app.forms.feature.md` | passed, 5/5 scenarios, 58 steps, 39.0 s | `20261220-100058-wdio-spec-forms` |

The first run of the dropdown scenario failed because the playbook assumed the wrong row order. Its moves were
corrected; the expected values were not changed. Not verified: Android, other screen sizes, and the upstream suite
itself on the same build.
