---
id: wdio-signup
title: "Sign up (WebdriverIO native demo app)"
app:
  ios: org.wdiodemoapp
  android: com.wdiodemoapp
platforms: [ios, android]
tags: [smoke, signup]
data:
  email: test@webdriver.io
  # FLAGGED: public demo password of the open-source demo app, hard-coded in its upstream tests.
  # For a real app write `password: secret:<name>` and never commit the value.
  password: "Test1234!"
source: "https://github.com/webdriverio/appium-boilerplate/blob/993f1af009aba86f31beb26296b7bc40074eddbc/tests/features/signup.feature"
---
# Feature: Signup

`@smoke`
## Scenario: Successful Signup

<!-- Original: Given I am on the signup tab -->
* Given the app is launched
* And I tap the "Login" tab
* Then I should see "Login / Sign up Form"

<!-- Original: When I enter valid signup credentials -->
* When I tap "Sign up"
* And I enter "${email}" into the "input-email" field
* And I enter "${password}" into the "input-password" field
* And I enter "${password}" into the "input-repeat-password" field
* And I tap "SIGN UP"

<!-- Original: Then I should see a Signed Up alert -->
* Then I should see "Signed Up"

<!-- Original: And the alert should be closed when I click on OK -->
* When I tap "OK"
* Then I should not see "You successfully signed up!"

## Notes for the agent

- The tab bar is at the bottom. The Login tab holds two forms, switched by the `Login` and `Sign up` texts above the fields. The login form is selected after launch.
- `LOGIN` (the submit button, upper case), `Login` (form selector and tab) and `Login / Sign up Form` (title) differ only in case or length: match exactly.
- The result alert appears about 1.5 seconds after the submit button is tapped (the app simulates a server call).
- If the keyboard hides the submit button, dismiss it by tapping outside it, then tap the button. The original test does this.
- On iOS only the text fields expose their React Native `testID`; the buttons appear as their visible text.
