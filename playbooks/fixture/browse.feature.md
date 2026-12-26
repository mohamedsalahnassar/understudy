---
id: shop-browse
title: "Browse prices when signed in"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [fixture]
requires: [logged-in]
---
# Feature: Browse prices when signed in

Our own fixture app (fixtures/apps/ShopFixture); baseline of the seeded-change corpus.

## Scenario: Look at two products

* Given the app is launched
* Then I should see "Products"
* When I tap "Notebook"
* Then I should see "$7.00"
* When I tap "Back"
* And I tap "Backpack"
* Then I should see "$45.00"
