# Prerequisites, setup and backend checks

A playbook says what must be true before it starts (`requires`), what it leaves behind (`provides`) and what it makes
false (`invalidates`). Before the first step, the planner makes every `requires` predicate true, without a model where
it can, and prints how it did that. A playbook can also run tool calls before and after its steps (`setup`,
`teardown`) and check the backend from a step (`assertions` referenced as `[id]`). Tools come from the suite's tool
catalogue, `.suite/tools.yaml` (see [tools.md](tools.md)).

## Predicates

| Written | Name | Arguments | Operator and value |
|---|---|---|---|
| `user.logged_in(role=retail)` | `user.logged_in` | `role=retail` | none |
| `cart.items == 1` | `cart.items` | | `==` `1` |
| `cart.item.sku == "SKU-MUG-01"` | `cart.item.sku` | | `==` `SKU-MUG-01` |
| `screen == Settings` | `screen` | | `==` `Settings` |
| `cart.has_items` | `cart.has_items` | | none |

Operators: `==`, `!=`, `>=`, `<=`, `>`, `<`. Quotes around a value are optional. Before use, `{{data.x}}`,
`{{captured.x}}` and `<column>` (an Examples column of the first scenario that runs) are filled in.

## How a predicate is met

For each `requires` entry, in order, the planner tries:

1. **cached**: it was made true earlier in this device session (same device, app and launch arguments, same engine
   process) and nothing has invalidated it since. If its recipe has a probe, the probe must still agree (an app that
   was relaunched may have forgotten a login); if it doesn't, the fact is dropped and the steps below run;
2. **probe**: the recipe's read-only tool says it already holds;
3. **tool**: the recipe's `satisfy` steps (API calls, a deep link) make it true, and the probe, if there is one, agrees
   (asked again for up to 3 s, since an app takes a moment to act on a deep link);
4. **playbook**: another playbook of the same suite whose `provides` matches runs first, as its own run with its own
   result, setup and teardown (the suite is the folder that holds `.suite/`, else the playbook's folder);
5. **appMap**: for `screen == X`, a route through the App Map from the current screen is replayed.

If none works, the run is **blocked**: `status: skipped` with `blocked` in the result, the steps don't run, teardown
still runs, and `run --ci` exits 4. A provider playbook that fails blocks its dependents; they don't fail. When the
last tool call failed with an `environment:` error (backend down), the block is `environment`; a policy denial is
`policy`; anything else is `prerequisite`.

The plan is printed before the first step and again when it has run:

```
Plan:
  ✓ user.logged_in(role=retail)  ← tool: shop-api.create_test_user(role=retail) → open shopfixture://session?token=…  412 ms
  ✓ cart.items == 1  ← tool: shop-api.reset_cart() → shop-api.add_to_cart(sku=SKU-MUG-01) ×1  96 ms
```

It is also in `result.json` (`plan`), the `--json` events (`{"plan": …}`), the HTML and Markdown reports, the MCP
`run_playbook` result.

### The device session

Satisfied predicates are remembered per device + app + launch arguments for as long as the engine process lives (an
MCP server, one `run` of several playbooks in process). They are forgotten when the app is launched
with `reset`, and when a playbook's `invalidates` names them: invalidating `cart.has_items` forgets every `cart.…`
fact. A playbook that passes adds its `provides` (a new value replaces the old one: `cart.items == 0` replaces
`cart.items == 1`). A fact without a probe is also forgotten when a playbook that doesn't require it has run, because
nobody can tell what that one did, and when a playbook fails. Give a recipe a `probe` to keep it. The app is restarted for every playbook and may have
forgotten what was remembered, such as a login. If the very first step then fails, before anything was done or checked, the prerequisite is
made true again and that step is repeated once, with a warning. Nothing is kept on disk: an app relaunched by another process may have forgotten a login.

## Recipes: `.suite/prerequisites.yaml`

Found like `.suite/tools.yaml`: the first one walking up from the playbook's folder. Keys are predicate names.

```yaml
user.logged_in:
  probe:   { tool: shop-api.get_session, expect: { "$.logged_in": true } }
  satisfy:
    - { tool: shop-api.create_test_user, args: { role: "{{args.role}}" }, capture: { token: "$.token" } }
    - { open_url: "shopfixture://session?token={{captured.token}}" }
cart.items:
  probe:   { tool: shop-api.get_cart, expect: { "$.count": "{{value}}" } }
  satisfy:
    - { tool: shop-api.reset_cart }
    - { tool: shop-api.add_to_cart, args: { sku: "{{data.sku}}" }, repeat: "{{value}}" }
```

| Key | Meaning |
|---|---|
| `probe` | One read-only tool call. The predicate holds when the call works and every `expect` path has the value. |
| `satisfy` | Steps run in order; the first that fails stops them. |
| `tool`, `args` | A catalogue tool and its arguments. |
| `expect` | `"$.path": value`. Paths: `$.a.b`, `$.items[0].sku`, `$["odd key"]`. `1`, `1.0` and `"1"` compare equal. |
| `capture` | `name: "$.path"`: the value goes to `captured.name` for later steps, `teardown` and assertions. |
| `repeat` | Run this step N times (`"{{value}}"`: the predicate's value). |
| `open_url` | Open a deep link on the device (`simctl openurl` on iOS, a VIEW intent on Android). |

Placeholders in recipes: `{{args.x}}` (the predicate's arguments), `{{value}}` (its value), `{{data.x}}`,
`{{captured.x}}`. With an operator other than `==`, `expect` entries written as `{{value}}` use that operator
(`cart.items >= 2` passes with a count of 3).

A recipe needs no tool catalogue when it only opens a link. The demo app's suite does this on both platforms
(`playbooks/wdio/.suite/prerequisites.yaml`, used by `login-deeplink.feature.md`):

```yaml
app.tab:
  satisfy:
    - { open_url: "wdio://{{value}}" }     # requires: ["app.tab == login"] opens wdio://login on iOS and on Android
```

On iOS the system asks "Open in <app>?"; the playbook answers it with `interruptions: {"Open in": accept}`.

The planner launches the app (with the playbook's `launch:` arguments) before it starts, so deep links reach a running
app, and the first scenario then starts where the plan left the app instead of relaunching it.

## Setup and teardown

```yaml
setup:
  - tool: shop-api.reset_cart
    args: { user: "{{data.user}}" }
teardown:
  - tool: shop-api.cancel_order
    args: { order_id: "{{captured.order_id}}" }
    when: captured.order_id
```

`setup` runs after the plan. A failed setup call blocks the run (`environment` when its error starts `environment:`,
else `prerequisite`) and skips the steps. `teardown` runs once at the end of the playbook, whatever happened (pass,
fail, block). An entry whose `when` value is empty is skipped; a failing teardown call is a warning. Records are in
`result.json` as `setupCalls` and `teardownCalls`.

## Captures

A step that ends in `, captured as <name>` reads a value off the screen into `captured.<name>`:

```
* Then I see the **Order number** like `A-12345678`, captured as order_id
```

With a backticked example, the first text on screen shaped like it is taken (letters for letters, digits for digits:
`A-12345678` matches `A-00412345`). Without one, the value next to the bold or quoted label is taken. The step waits
up to the assertion window, and fails if nothing matches. It counts as a check.

## Typed checks

```yaml
assertions:
  order-in-backend:
    tool: orders-mcp.get_order
    args: { order_id: "{{captured.order_id}}" }
    expect: { "$.status": "PAID", "$.lines[0].sku": "<sku>", "$.lines[0].qty": 1 }
    retry: { every: 2s, for: 30s }
  no-error-toasts:
    judge: "No error banner, toast or alert is visible on the confirmation screen."
    advisory: true
```

A step ending in `[order-in-backend]` runs that check instead of reading the screen. A tool check calls the tool every
`every` until `expect` holds or `for` has passed:

| At the end of the window | Step | Run |
|---|---|---|
| `expect` holds | passed, tool records attached | |
| a wrong value, or a 4xx such as 404 | failed, `assertionFailed`, change `regression` | failed (exit 1); never healed, no proposal |
| an `environment:` error (connection refused, 5xx) | skipped | blocked `environment` (exit 4) |
| denied by policy | skipped | blocked `policy` (exit 4) |

A `judge` check asks the L3 judge about the current screen. `advisory: true` never fails a run: a "no" or an
unavailable judge becomes a warning.

Tool calls are written, redacted, to `<run dir>/tools.jsonl` (the catalogue's audit file) and into the step's
`toolCalls`; the HTML report shows request and response under each step.

## Assuming a fact

`run --assume <predicate>` (repeatable; MCP `run_playbook` takes `assume: [...]`) declares a fact already true for this
run. The plan lists it as `cached` with the detail "assumed by --assume", and the planner neither probes nor satisfies
it, so no tool call and no provider playbook runs for it. A bare name (`--assume logged-in`) covers every predicate with
that name; with arguments or a value (`--assume "user.logged_in(role=retail)"`) only predicates that agree match.
Use it when CI starts from a known state, for example a pre-created account, or when the app under test is launched
already signed in by a launch argument. An assumption that is wrong shows up as a failed step, not as a blocked run.

## Not yet

- Learned `requires` edges (a provider prepended after a "precondition missing" failure, proposed for approval) and
  suite batching (sharing one login across playbooks, fan-out over devices) are planned, not built.
- `device:` entries in `setup` (permissions, simulator state) are refused for now; use a tool.
- The plan uses the Examples row of the first selected scenario, and teardown runs once per playbook.
- Tool calls carry the run's W3C `traceparent`, not one per step.
