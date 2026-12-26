---
id: wdio-login-deeplink
title: "Login, reached by a deep link (prerequisite planner)"
app:
  ios: org.wdiodemoapp
  android: com.wdiodemoapp
platforms: [ios, android]
tags: [login, prerequisites]
requires:
  - "app.tab == login"          # .suite/prerequisites.yaml: open wdio://login, no taps on the tab bar
interruptions:
  "Open in": accept             # iOS asks "Open in <app>?" for a custom scheme; Android opens the app straight away
data:
  email: test@webdriver.io
  # FLAGGED: public demo password of the open-source demo app, hard-coded in its upstream tests.
  password: "Test1234!"
source: "https://github.com/webdriverio/appium-boilerplate/blob/993f1af009aba86f31beb26296b7bc40074eddbc/tests/features/login.feature (same flow as login.feature.md; the deep link in front is hand-written)"
---
# Feature: Login after a deep link

`login.feature.md` taps the Login tab itself. Here the planner gets the app to the login form first, with the same recipe on iOS and
Android, and the steps start at the form.

## Scenario: Successful login from the login form

* Given I should see "Login / Sign up Form"
* When I enter "${email}" into the "input-email" field
* And I enter "${password}" into the "input-password" field
* And I tap "LOGIN"
* Then I should see "Success"
* When I tap "OK"
* Then I should not see "You are logged in!"
