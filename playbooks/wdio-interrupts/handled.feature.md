---
id: wdio-interrupts-handled
title: "Interruptions the playbook expects"
app:
  ios: org.wdiodemoapp
platforms: [ios]
tags: [interruptions]
source: "hand-written"
reset: perScenario
interruptions:
  "access your camera": accept
  "access your microphone": dismiss
  "This button is active": dismiss
  default: fail
---
# Feature: Interruptions the playbook expects

No step answers these pop-ups. The front-matter says how, and each step that met one is marked in the report. iOS takes a second or two to bring up
the first permission prompt, hence the waits.

## Scenario: Permission prompts are answered and the next step goes on

* Given the app is launched
* When I tap the "Menu" tab
* And I tap "Permissions"
* Then I should see "Photo library"
* When I tap "permission-switch-camera"
* And I wait 3 seconds
* And I tap "permission-switch-microphone"
* And I wait 3 seconds
* Then I should see "Photo library"

## Scenario: An alert of the app is closed and the next step goes on

* Given the app is launched
* When I tap the "Forms" tab
* And I tap "Active"
* And I tap the "Login" tab
* Then I should see "Login / Sign up Form"
