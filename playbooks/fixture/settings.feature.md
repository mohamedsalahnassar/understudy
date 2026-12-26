---
id: shop-settings
title: "Turn notifications off"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [fixture]
data:
  email: ada@example.com
  password: "secret123"
---
# Feature: Turn notifications off

Our own fixture app (fixtures/apps/ShopFixture); baseline of the seeded-change corpus.

## Scenario: Switch notifications off

* Given the app is launched
* When I enter "${email}" into the "email" field
* And I enter "${password}" into the "password" field
* And I tap "Log in"
* And I tap "Settings"
* Then I should see "Notifications are on"
* When I tap "Notifications"
* Then I should see "Notifications are off"
