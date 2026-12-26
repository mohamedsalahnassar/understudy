---
id: shop-backend-checkout
title: "Checkout, order checked in the backend"
app:
  ios: dev.fixture.shop
platforms: [ios]
tags: [shop-backend]
env: local
requires:
  - "user.logged_in(role=retail)"
  - "cart.items == 1"
  - 'cart.item.sku == "{{data.sku}}"'
provides:
  - "cart.items == 0"
invalidates: ["cart.has_items"]
interruptions: accept   # iOS asks "Open in ShopFixture?" for the deep link
launch: { args: [-api, "http://127.0.0.1:8790"] }
data:
  sku: SKU-MUG-01
  card: "secret://env/SHOP_FIXTURE_CARD"

teardown:
  - tool: shop-api.cancel_order
    args: { order_id: "{{captured.order_id}}" }
    when: captured.order_id
tools:
  prefer: ["shop-api.*", "orders-mcp.get_order"]
assertions:
  order-in-backend:
    tool: orders-mcp.get_order
    args: { order_id: "{{captured.order_id}}" }
    expect: { "$.status": "PAID", "$.lines[0].sku": "{{data.sku}}", "$.lines[0].qty": 1 }
    retry: { every: 2s, for: 20s }
---
# Feature: Checkout with a saved card

A signed-in retail customer pays for the one mug in the cart and sees an order number that the backend records as paid.

## Scenario: Buy one mug

* When I tap "Cart"
* Then I should see "Total: $12.00"
* When I tap "Checkout"
* And I tap "Standard delivery"
* And I enter "Ada" into the "ship-name" field
* And I enter "1 Loop Road" into the "ship-street" field
* And I tap "Continue"
* And I enter "${card}" into the "card" field
* And I tap "Place order"
* Then I should see "Order confirmed"
* And I see the **Order number** like `A-12345678`, captured as order_id
* And the backend confirms the order [order-in-backend]

## Notes for the agent

- The order number is on the confirmation screen under "Order number:".
