# Playbooks in short

```markdown
---
id: checkout-voucher                # unique; what was learned hangs on it. Don't change it
app: { ios: com.example.shop, android: com.example.shop }
reset: once                         # start without data from earlier runs
covers: [Sources/Checkout]          # the code this test answers for (paths or globs), for `affected`
data: { email: sam@example.com, password: "secret:shop-password" }
---
# Feature: Vouchers

## Scenario: A voucher lowers the total

* Given the app is launched
* When I enter "${email}" into the "Email" field
* And I tap "Log in"
* And if I see "Allow notifications", I tap "Not now"
* And I tap "Add to cart" 2 times
* And I enter "TENOFF" into the "Voucher" field
* And I tap "Apply"
* Then I should see "Total: $21.60"
```

## What happens when it runs

1. The file is read and checked: every scenario needs a check, every `${name}` a value.
2. The app is started, clean if `reset` says so. Prerequisites and stubs are set up.
3. For each step the program reads the screen's elements (names, kinds, places) and finds the one the step means: first from **memory** of
   earlier runs, then by **matching the wording**, and only then, if the policy allows it, by asking a **model**.
4. It does the action, waits until the screen is still, and saves a picture.
5. A check looks at the live screen, for up to three seconds. **It is never bent.** A button that was renamed may be found again, but then the step is marked for a
   person to look at.
6. What worked is remembered for the next run.

So: the names in quotes must be what the app really shows or its accessibility identifiers. `look` (MCP) and the pictures of a run tell you.

## Wording that needs no model

| Do | Check |
|---|---|
| `the app is launched` | `I should see "X"` |
| `I tap "X"`, `I tap the "X" tab`, `I tap "Add" next to "Mug"` | `I should not see "X"` |
| `I enter "v" into the "F" field`, `I clear the "F" field` | `the "F" field should contain "v"`, or `should be "v"` |
| `I scroll down`, `I swipe left on "X"`, `I long press "X"`, `I go back` | `I should be on the "X" screen` |
| `<action> 3 times` | |
| `<action> until I see "X"`, with `, at most 5 times` if you like | |
| `if I see "X", <action>` | |

Use `if` for things that really come and go (a permission prompt, a tip), never to step around something that should be there.
Use exact checks for everything that matters. "Then it looks right" goes to a model, and models can be wrong. No dates or times of today. No waits: the
program waits by itself.

## A server that does what you say

For a refused payment, an empty list or a slow answer. The app must read its server's address from a launch setting:

```yaml
stubs:
  upstream: http://127.0.0.1:8080        # optional: where all other calls go
  routes:
    - { on: "POST /orders", status: 503, times: 1 }          # the first call fails
    - { on: "POST /orders", status: 201, body: { id: A-1 } }  # the next ones don't
    - { on: "GET /cart", delay: 3s, body: { items: [] } }
launch: { args: [-api, "{{stubs.url}}"] }                     # Android: env: { api: "{{stubs.url}}" }, a string extra
```

## A look inside the app

When the screen can't show it. Name the check, and end a step with that name in square brackets:

```yaml
assertions:
  saved:  { tool: app.database, args: { file: Documents/shop.sqlite, query: "select id from orders" }, expect: { "$.count": 1 } }
  file:   { tool: app.file, args: { path: Documents/last.json }, expect: { "$.json.items": 3 } }
  flag:   { tool: app.preference, args: { key: onboarded }, expect: { "$.value": true } }
  called: { tool: app.requests, args: { on: "POST /orders" }, expect: { "$.count": 2 } }     # needs stubs
```

`* And the order was saved [saved]`. It reads, and never writes. On Android the build must be debuggable. Prefer what a user can see: a test of
the insides breaks when you tidy up the insides.
