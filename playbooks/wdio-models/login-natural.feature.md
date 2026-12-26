---
id: wdio-login-natural
title: "Login, written in free-form language (exercises the model lanes)"
app:
  ios: org.wdiodemoapp
  android: com.wdiodemoapp
platforms: [ios, android]
tags: [models, login]
data:
  email: test@webdriver.io
  # FLAGGED: public demo password of the open-source demo app.
  password: "Test1234!"
source: "hand-written; same flow as login.feature.md, phrased so the heuristic lane cannot parse it"
---
# Feature: Login in natural language

## Scenario: Log in with the demo account

* Given the app is launched
* When I open the login screen using the tab bar at the bottom
* And I put ${email} in the email address box
* And I put ${password} in the password box
* And I submit the login form
* Then a confirmation saying the login succeeded is shown
* When I dismiss the confirmation
* Then I should not see "You are logged in!"

## Notes for the agent

- The submit button reads `LOGIN` in capitals; the tab is `Login`.
- The confirmation is a native alert titled "Success" with an OK button.
