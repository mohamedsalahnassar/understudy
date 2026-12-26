---
id: wdio-android-interrupts-cleanup
title: "Android: closes prompts that a run left open"
app:
  android: com.wdiodemoapp
platforms: [android]
tags: [interruptions, android, action-only]
interruptions: dismiss
---
# Feature: Clean up (Android)

A permission dialog is a window of the permission controller and outlives the app's process, so the next run would meet it.

## Scenario: Close what is open

* Given the app is launched
* When I wait 3 seconds
* And I tap the "Home" tab
