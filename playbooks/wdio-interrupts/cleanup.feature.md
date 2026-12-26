---
id: wdio-interrupts-cleanup
title: "Closes prompts that a run left open"
app:
  ios: org.wdiodemoapp
platforms: [ios]
tags: [interruptions, action-only]
interruptions: dismiss
---
# Feature: Clean up

A permission prompt survives a restart of the app, so the next run on this simulator would meet it.

## Scenario: Close what is open

* Given the app is launched
* When I wait 3 seconds
* And I tap the "Home" tab
