---
id: wdio-android-interrupts-unknown
title: "Android: an unexpected prompt fails the step"
app:
  android: com.wdiodemoapp
platforms: [android]
tags: [interruptions, android]
source: "hand-written"
reset: perScenario
---
# Feature: An unexpected prompt (Android)

## Scenario: Nobody said what to do with the camera prompt

This run must FAIL once the prompt is up, with `unexpectedScreen`, and leave the prompt unanswered.

* Given the app is launched
* When I tap the "Menu" tab
* And I tap "Permissions"
* And I tap "permission-switch-camera"
* And I wait 3 seconds
* And I tap "permission-switch-microphone"
* Then I should see "Photo library"
