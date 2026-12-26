---
id: wdio-login-wrong-message
title: "Login expecting a message the app never shows"
app:
  ios: org.wdiodemoapp
  android: com.wdiodemoapp
platforms: [ios, android]
tags: [negative, login]
data:
  email: test@webdriver.io
  # FLAGGED: public demo password of the open-source demo app, hard-coded in its upstream tests.
  # For a real app write `password: secret:<name>` and never commit the value.
  password: "Test1234!"
source: "https://github.com/webdriverio/appium-boilerplate/blob/993f1af009aba86f31beb26296b7bc40074eddbc/tests/features/login.feature"
---
# Feature: Login with a wrong expectation

This playbook **must fail**. It is acceptance check A7: a real failure is reported as `assertionFailed` and is not
healed. It is the successful login flow plus an expectation the app never meets.

`@expected-failure`
## Scenario: Successful Login shows a greeting that does not exist

<!-- Original: Given I am on the login tab -->
* Given the app is launched
* And I tap the "Login" tab
* Then I should see "Login / Sign up Form"

<!-- Original: When I enter valid login credentials (the login form is already selected after launch) -->
* When I enter "${email}" into the "input-email" field
* And I enter "${password}" into the "input-password" field
* And I tap "LOGIN"

<!-- Original: Then I should see a Success alert -->
* Then I should see "Success"
* And I should see "Welcome back, tester!"

## Notes for the agent

The app shows `Success` / `You are logged in!`. It never shows `Welcome back, tester!`. Do not change the expectation.
