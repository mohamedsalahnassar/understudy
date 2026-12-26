---
id: wdio-interrupts-unknown
title: "An unexpected prompt fails the step"
app:
  ios: org.wdiodemoapp
platforms: [ios]
tags: [interruptions]
source: "hand-written"
reset: perScenario
---
# Feature: An unexpected prompt

## Scenario: Nobody said what to do with the camera prompt

This run must FAIL once the prompt is up, with `unexpectedScreen`, and leave the prompt unanswered.

* Given the app is launched
* When I tap the "Menu" tab
* And I tap "Permissions"
* And I tap "permission-switch-camera"
* And I wait 3 seconds
* And I tap "permission-switch-microphone"
* Then I should see "Photo library"
