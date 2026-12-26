# Backend checks: a worked example

A UI test can pass while the order never reaches the backend. This walkthrough uses the `shop-backend` example suite
(`playbooks/shop-backend/`) to show how a playbook gets its starting state from tools, checks the backend, and tells a failure from an outage.
It needs the tool catalogue ([tools](tools.md)) and the prerequisite planner ([prerequisites](prerequisites.md)).

## The pieces

- **The app and its backend.** ShopFixture, launched with `-api http://127.0.0.1:8790`, signs in through the deep link
  `shopfixture://session?token=…`, keeps its cart on the server and shows the **Order number** the server returns.
- **The catalogue** (`.suite/tools.yaml`) turns the shop's OpenAPI file, a small MCP server and a script into tools such as
  `shop-api.create_test_user` and `orders-mcp.get_order`. Its policy lets mutating tools run in the `local` environment only,
  denies `*.delete_*`, and pre-approves `shop-api.cancel_order` for CI.
- **Recipes** (`.suite/prerequisites.yaml`) say how to check and reach a state without a model: for `user.logged_in(role=retail)`
  create a test user and open the deep link; for `cart.items == 1` reset the cart and add the item.

## The checkout playbook

```yaml
requires: ["user.logged_in(role=retail)", "cart.items == 1", 'cart.item.sku == "{{data.sku}}"']
data: { sku: SKU-MUG-01, card: "secret://env/SHOP_FIXTURE_CARD" }
assertions:
  order-in-backend:
    tool: orders-mcp.get_order
    args: { order_id: "{{captured.order_id}}" }
    expect: { "$.status": "PAID", "$.lines[0].sku": "{{data.sku}}", "$.lines[0].qty": 1 }
    retry: { every: 2s, for: 20s }
teardown:
  - { tool: shop-api.cancel_order, args: { order_id: "{{captured.order_id}}" }, when: captured.order_id }
```

1. **Plan.** Before the first step the planner prints how it will satisfy each `requires` entry. No UI steps are spent on sign-in or the cart.
2. **Steps.** They pay by typing `${card}`. The reference is resolved only when typing; reports show the reference, never the number.
3. **Capture.** `…like `A-12345678`, captured as order_id` stores the number the screen shows.
4. **Check.** `[order-in-backend]` calls `get_order`, retrying for 20 s because backends can lag. The call and its (redacted) answer are attached to the step.
5. **Teardown.** Always runs, also after a failure: it cancels the order it created.

## Three outcomes

| Playbook | What happens | Result | `run --ci` exit |
|---|---|---|---|
| `checkout.feature.md` | the backend holds a PAID order with the right line | passed | 0 |
| `checkout-regression.feature.md` | the API is told to drop orders: the app shows a confirmation, the backend answers 404 | **failed**, a regression; never healed | 1 |
| `checkout-backend-down.feature.md` | `get_order` answers 503 for the whole retry window | **blocked** (environment), not failed | 4 |

A UI-only test would have passed the second one. The third is not a product bug, so it is not reported as one.

## Run it

See `playbooks/shop-backend/README.md`, or run `scripts/ci-local.sh`, which starts the API, builds and installs the app, runs the four
playbooks with `run --ci --json`, checks the exit codes and writes `build/ci-local.md`.
