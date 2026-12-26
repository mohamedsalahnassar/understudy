---
id: shop-login-error
title: "Wrong password is refused"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [fixture]
data:
  email: ada@example.com
---
# Feature: Wrong password is refused

Our own fixture app (fixtures/apps/ShopFixture); baseline of the seeded-change corpus.

## Scenario: Wrong password

* Given the app is launched
* When I enter "${email}" into the "email" field
* And I enter "wrong-one" into the "password" field
* And I tap "Log in"
* Then I should see "Wrong email or password"
* And I should see "Welcome"
