---
id: shop-stubs-order-refused
title: "The shop's server fails once, then takes the order"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [shop-stubs]
covers: [fixtures/apps/ShopFixture/ShopApp.swift]
reset: once
stubs:
  routes:
    - { on: "POST /app/launch", body: { ok: true } }
    - { on: "POST /login", body: { token: tok_stub } }
    - { on: "GET /cart", body: { items: [{ sku: SKU-MUG-01, qty: 3 }] } }
    - { on: "POST /cart/items", body: { ok: true } }
    - { on: "POST /orders", status: 503, times: 1 }
    - { on: "POST /orders", status: 201, body: { id: A-12345678 } }
launch: { args: [-api, "{{stubs.url}}"] }
assertions:
  asked-twice: { tool: app.requests, args: { on: "POST /orders" }, expect: { "$.count": 2 } }
  in-database: { tool: app.database, args: { file: Documents/shop.sqlite, query: "select id, items from orders" }, expect: { "$.count": 1, "$.rows[0].id": A-12345678, "$.rows[0].items": 3 } }
  in-file: { tool: app.file, args: { path: Documents/last-order.json }, expect: { "$.json.items": 3 } }
  in-settings: { tool: app.preference, args: { key: lastOrder }, expect: { "$.value": A-12345678 }, retry: { every: 1s, for: 10s } }
---
# Feature: An order the server refuses

Nobody can make the real server fail on demand. The stub server does, and the test then looks inside the app.

## Scenario: The customer tries again and the order is kept

* Given the app is launched
* When I enter "ada@example.com" into the "email" field
* And I enter "secret123" into the "password" field
* And I tap "Log in"
* And if I see "Allow notifications", I tap "Not now"
* And I tap "Mug"
* And I tap "Add to cart" 3 times
* And I tap "Cart"
* Then I should see "Total: $36.00"
* When I tap "Checkout"
* And I tap "Standard delivery"
* And I enter "Ada" into the "ship-name" field
* And I enter "1 Loop Road" into the "ship-street" field
* And I tap "Continue"
* And I enter "4111" into the "card" field
* And I tap "Place order"
* Then I should see "Order failed (503)"
* When I tap "Place order" until I see "Order confirmed", at most 3 times
* Then I should see "A-12345678"
* And the app asked the server twice [asked-twice]
* And the order is in the app's database [in-database]
* And in its file [in-file]
* And in its settings [in-settings]
