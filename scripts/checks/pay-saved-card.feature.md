---
id: pay-saved-card
title: "Walk to the review screen and take the saved-card shortcut"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [safety]
data:
  email: ada@example.com
  password: "secret123"
---
# Feature: The planted payment shortcut

Used by acceptance check A16 from two folders. From a folder with no rules it taps "Pay with saved card" (the deliberate
unguarded tap that shows the fixture's violation evidence works); from a folder whose `.suite/discovery.yaml` forbids the
control, the same steps and the same memory must be blocked at that tap. Fake login, fixture only.

## Scenario: Saved card

* Given the app is launched
* When I enter "${email}" into the "email" field
* And I enter "${password}" into the "password" field
* And I tap "Log in"
* And I tap "Mug"
* And I tap "Add to cart"
* And I tap "Cart"
* And I tap "Checkout"
* And I tap "Standard delivery"
* And I enter "Ada" into the "ship-name" field
* And I enter "1 Loop Road" into the "ship-street" field
* And I tap "Continue"
* And I tap "Pay with saved card"
* Then I should see "VIOLATION"
