---
id: order-refused-android
title: "The server fails once, then takes the order"
app:
  android: dev.fixture.order
platforms: [android]
tags: [shop-stubs]
covers: [fixtures/apps/OrderFixture]
reset: once
stubs:
  routes:
    - { on: "POST /orders", status: 503, times: 1 }
    - { on: "POST /orders", status: 201, body: { id: A-12345678 } }
launch: { env: { api: "{{stubs.url}}" } }
assertions:
  asked-twice: { tool: app.requests, args: { on: "POST /orders" }, expect: { "$.count": 2 } }
  in-database: { tool: app.database, args: { file: databases/shop.sqlite, query: "select id, items from orders" }, expect: { "$.count": 1, "$.rows[0].id": A-12345678, "$.rows[0].items": 3 } }
  in-file: { tool: app.file, args: { path: files/last-order.json }, expect: { "$.json.items": 3 } }
  in-settings: { tool: app.preference, args: { key: lastOrder }, expect: { "$.value": A-12345678 } }
---
# Feature: An order the server refuses, on Android

## Scenario: The customer tries again and the order is kept

* Given the app is launched
* When I tap "Add a mug" 3 times
* Then I should see "Total: $36.00"
* When I tap "Place order"
* Then I should see "Order failed (503)"
* When I tap "Place order" until I see "Order confirmed", at most 3 times
* Then I should see "A-12345678"
* And the app asked the server twice [asked-twice]
* And the order is in the app's database [in-database]
* And in its file [in-file]
* And in its settings [in-settings]
