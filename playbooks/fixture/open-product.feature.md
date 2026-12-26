---
id: shop-open-product
title: "Open a product when signed in"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [fixture]
requires: [logged-in]
---
# Feature: Open a product when signed in

Our own fixture app; the first step after launch is an action, so a changed start screen is met by one.

## Scenario: Look at the notebook

* Given the app is launched
* When I tap "Notebook"
* Then I should see "$7.00"
