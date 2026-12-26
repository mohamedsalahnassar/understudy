---
id: wdio-spec-login
title: "Login spec: log in and sign up"
app:
  ios: org.wdiodemoapp
  android: com.wdiodemoapp
platforms: [ios, android]
tags: [imported, login]
data:
  email: test@webdriver.io
  # FLAGGED: public demo password of the open-source demo app, hard-coded in its upstream tests.
  # For a real app write `password: secret:<name>` and never commit the value.
  password: "Test1234!"
source: "https://github.com/webdriverio/appium-boilerplate/blob/993f1af009aba86f31beb26296b7bc40074eddbc/tests/specs/app.login.spec.ts"
---
# Feature: Login form

Imported from the mocha spec `app.login.spec.ts` and refined by hand (see IMPORT_REPORT.md).

## Background:

<!-- Original: await TabBar.waitForTabBarShown() -->
* Given the app is launched
* Then I should see "Home"

<!-- Original: await TabBar.openLogin() -->
* When I tap the "Login" tab

<!-- Original: await LoginScreen.waitForIsShown(true) -->
* Then I should see "Login / Sign up Form"

## Scenario: should be able login successfully

<!-- Original: await LoginScreen.tapOnLoginContainerButton() (the login form is already selected after a launch) -->
<!-- Original: await LoginScreen.submitLoginForm({ username, password }) -->
* When I enter "${email}" into the "input-email" field
* And I enter "${password}" into the "input-password" field
* And I tap "LOGIN"

<!-- Original: await expect(await NativeAlert.text()).toContain('Success') -->
* Then I should see "Success"

<!-- Original: await NativeAlert.topOnButtonWithText('OK'); await NativeAlert.waitForIsShown(false) -->
* When I tap "OK"
* Then I should not see "Success"

## Scenario: should be able sign up successfully

<!-- Original: await LoginScreen.tapOnSignUpContainerButton() -->
* When I tap "Sign up"

<!-- Original: await LoginScreen.submitSignUpForm({ username, password }) -->
* And I enter "${email}" into the "input-email" field
* And I enter "${password}" into the "input-password" field
* And I enter "${password}" into the "input-repeat-password" field
* And I tap "SIGN UP"

<!-- Original: await expect(await NativeAlert.text()).toContain('Signed Up') -->
* Then I should see "Signed Up"

<!-- Original: await NativeAlert.topOnButtonWithText('OK'); await NativeAlert.waitForIsShown(false) -->
* When I tap "OK"
* Then I should not see "Signed Up"

## Notes for the agent

- `LOGIN` is the submit button, `Login` the form selector and the tab: match the case exactly.
- The alert appears about 1.5 seconds after the submit button is tapped.
- On iOS only the text fields expose their React Native testID; buttons appear as their visible text.
