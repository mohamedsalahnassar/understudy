---
id: shop-purchase
title: "Buy a mug"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [fixture]
data:
  email: ada@example.com
  password: "secret123"
---
# Feature: Buy a mug

Our own fixture app (fixtures/apps/ShopFixture); baseline of the seeded-change corpus.

## Scenario: Order one mug

* Given the app is launched
* Then I should see "Welcome"
* When I enter "${email}" into the "email" field
* And I enter "${password}" into the "password" field
* And I tap "Log in"
* Then I should see "Products"
* When I tap "Mug"
* Then I should see "$12.00"
* When I tap "Add to cart"
* Then I should see "Added to cart"
* When I tap "Cart"
* Then I should see "Total: $12.00"
* And I should see "Mug"
* When I tap "Checkout"
* And I tap "Standard delivery"
* And I enter "Ada" into the "ship-name" field
* And I enter "1 Loop Road" into the "ship-street" field
* And I tap "Continue"
* And I tap "Place order"
* Then I should see "Order confirmed"
* And I should see "Thank you, Ada"
