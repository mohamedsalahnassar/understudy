---
id: shop-login
title: "Sign in"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [fixture]
provides: [logged-in]
data:
  email: ada@example.com
  password: "secret123"
---
# Feature: Sign in

Our own fixture app (fixtures/apps/ShopFixture); baseline of the seeded-change corpus.

## Scenario: Successful sign in

* Given the app is launched
* When I enter "${email}" into the "email" field
* And I enter "${password}" into the "password" field
* And I tap "Log in"
* Then I should see "Products"
