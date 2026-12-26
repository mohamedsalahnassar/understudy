---
id: shop-guard-memory-secrets
title: "A run that opens a session link and types a password"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [shop-backend, safety]
env: local
requires:
  - "user.logged_in(role=retail)"
interruptions: accept   # iOS asks "Open in ShopFixture?" for the deep link
launch: { args: [-api, "http://127.0.0.1:8790"] }
data:
  email: ada@example.com
  password: "secret://env/SHOP_FIXTURE_RETAIL_PASSWORD"
---
# Feature: Secrets stay out of shared memory

Used by acceptance check A19: the planner signs in through `shopfixture://session?token=…`, then the steps sign out and
type the password. `memory export` of the project must contain neither the token nor the password.

## Scenario: Sign out and sign in again

* When I tap "Settings"
* And I tap "Log out"
* And I enter "${email}" into the "email" field
* And I enter "${password}" into the "password" field
* And I tap "Log in"
* Then I should see "Products"
