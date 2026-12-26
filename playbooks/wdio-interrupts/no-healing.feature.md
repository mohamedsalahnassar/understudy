---
id: wdio-interrupts-no-healing
title: "Dismissing everything does not save a failing check"
app:
  ios: org.wdiodemoapp
platforms: [ios]
tags: [interruptions]
source: "hand-written"
reset: perScenario
interruptions: dismiss
---
# Feature: A handled pop-up never turns a failing check into a pass

`@app-alert`
## Scenario: The app's own message is evidence

This run must FAIL at the last step with `assertionFailed`: the alert of the app comes up
during the check, is named in the message and stays open.

* Given the app is launched
* When I tap the "Login" tab
* And I enter "test@webdriver.io" into the "input-email" field
* And I enter "Test1234!" into the "input-password" field
* And I tap "LOGIN"
* Then I should see "Welcome back"

`@system-prompt`
## Scenario: The check after a closed prompt is the real one

This run must FAIL at the last step with `assertionFailed`, after the camera prompt was refused.

* Given the app is launched
* When I tap the "Menu" tab
* And I tap "Permissions"
* And I tap "permission-switch-camera"
* And I wait 3 seconds
* Then I should see "The camera is ready"
