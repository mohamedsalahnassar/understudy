---
id: shop-notifications
title: "Turn notifications off when signed in"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [fixture]
requires: [logged-in]
---
# Feature: Turn notifications off when signed in

Our own fixture app; the first step after launch is an action, so a changed start screen is met by one.

## Scenario: Switch notifications off

* Given the app is launched
* When I tap "Settings"
* Then I should see "Notifications are on"
* When I tap "Notifications"
* Then I should see "Notifications are off"
