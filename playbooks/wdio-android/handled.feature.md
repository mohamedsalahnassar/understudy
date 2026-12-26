---
id: wdio-android-interrupts-handled
title: "Android: pop-ups the playbook expects"
app:
  android: com.wdiodemoapp
platforms: [android]
tags: [interruptions, android]
source: "hand-written"
reset: perScenario
interruptions:
  "take pictures": accept
  "record audio": dismiss
  "This button is active": dismiss
  default: fail
---
# Feature: Pop-ups the playbook expects (Android)

Same flow as `playbooks/wdio-interrupts/handled.feature.md`, with the wording of Android's permission controller: no step answers these
pop-ups, the front-matter does.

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
