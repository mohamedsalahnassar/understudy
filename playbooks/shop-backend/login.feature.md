---
id: shop-backend-login
title: "Sign in with the form"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [shop-backend]
env: local
provides: ["user.logged_in(role=retail)"]
launch: { args: [-api, "http://127.0.0.1:8790"] }
data:
  email: ada@example.com
  password: "secret123"
---
# Feature: Sign in

The UI route to the same state the planner reaches with `shop-api.create_test_user` and a deep link.

## Scenario: Successful sign in

* Given the app is launched
* When I enter "${email}" into the "email" field
* And I enter "${password}" into the "password" field
* And I tap "Log in"
* Then I should see "Products"
