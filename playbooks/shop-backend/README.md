# shop-backend: backend validation example

Playbooks for the ShopFixture app with a local fake backend (`fixtures/shop-api/`). They show prerequisites
satisfied by tools instead of UI steps, a typed check against the backend, secrets by reference, and a run that is *blocked*, not failed,
when the backend is down. Walkthrough: [docs/guide/backend-checks.md](../../docs/guide/backend-checks.md).

| Playbook | Expected result | Exit code with `run --ci` |
|---|---|---|
| `login.feature.md` | UI sign-in passes; `provides: user.logged_in(role=retail)` | 0 |
| `checkout.feature.md` | login and cart come from tools; order number captured; `[order-in-backend]` passes; teardown cancels the order | 0 |
| `checkout-regression.feature.md` | the API is told to `drop_orders`: the app confirms, the backend has nothing | 1 (failed, regression) |
| `checkout-backend-down.feature.md` | `get_order` answers 503 | 4 (blocked, environment) |

## Set up

```sh
export SHOP_FIXTURE_ADMIN_TOKEN=fixture-admin-token   # fake; the API's default
export SHOP_FIXTURE_CARD=4242424242424242             # fake card number, read through secret://env/SHOP_FIXTURE_CARD

fixtures/shop-api/start.sh                            # http://127.0.0.1:8790, pid in .shop-api.pid; stop with stop.sh
fixtures/apps/build.sh                                # fixtures/apps/build/ShopFixture.app
scripts/device-lock.sh xcrun simctl install 1E15AB0F-5E36-4463-843D-1FE574119EAD fixtures/apps/build/ShopFixture.app
```

The app talks to the API only when launched with `-api <url>` (the playbooks' `launch:` key does that) or with `api=<url>` in
`Documents/variant.txt`. Without it ShopFixture behaves as it always did.

## Run

```sh
CLI=.build/release/understudy
for pb in login checkout checkout-regression checkout-backend-down; do
  curl -s -X POST http://127.0.0.1:8790/_reset >/dev/null
  scripts/device-lock.sh $CLI run playbooks/shop-backend/$pb.feature.md --project playbooks/shop-backend \
    --device 1E15AB0F-5E36-4463-843D-1FE574119EAD --policy local --ci --json; echo "$pb -> exit $?"
done
```

Or everything at once: `scripts/ci-local.sh` (also builds, installs and writes `build/ci-local.md`).

## What is in the suite folder

- `.suite/tools.yaml`: environment `local`; sources `shop-api` (OpenAPI), `orders-mcp` (stdio MCP) and `seed-loyalty` (script); the policy allows
  the mutating fixture tools in `local` only, denies `*.delete_*` and pre-approves `shop-api.cancel_order` for CI.
- `.suite/prerequisites.yaml`: recipes for `user.logged_in(role=…)`, `cart.items == N` and `cart.item.sku == X`.
- Paths in `tools.yaml` are relative to this folder.

## Notes

- Opening `shopfixture://session?token=…` makes iOS ask "Open in ShopFixture?". The checkout playbooks carry `interruptions: accept` for it (the map form `"Open in": accept` did not match this system prompt in a manual run; the scalar form does).
- The API is a test double: a user token acts as that user, the admin token acts as the most recently created test user, and
  `POST /_faults` / `POST /_reset` are test-only switches (see `fixtures/shop-api/openapi.yaml`).
