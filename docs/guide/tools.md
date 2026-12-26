# Tool catalogue

A playbook can check and prepare things the screen can't show: an order in the backend, a seeded user, a fault switch. Those are **tools**. They live in one catalogue, `.suite/tools.yaml`, and are chosen at run time. The model never sees a secret: arguments carry `secret://` references that are resolved only inside the call.

```
understudy tools list
understudy tools search "cancel an order" --prefer 'shop-api.*'
understudy tools call shop-api.get_order --args '{"order_id":"A-1"}' --env local
understudy tools call shop-api.cancel_order --args '{"order_id":"A-1"}' --approve shop-api.cancel_order
```

`call` prints the record as JSON and exits 0 on success, 1 on a failed call or denial, 2 when the environment is down (error starts `environment:`). Options: `--tools <path>`, `--env <profile>`, `--from <dir>`, `--approve <tool>` (repeatable), `--audit <file>`.

## `.suite/tools.yaml`

Found by walking up from the playbook's folder, or given with `--tools`. Relative paths (specs, commands, scripts) resolve from the **suite folder**, the one holding `.suite/`; the MCP server and scripts also start there.

```yaml
environments:                       # active: --env, else the playbook's `env:`, else the first
  local:   { base_url: "http://127.0.0.1:8790" }
  staging: { base_url: "https://shop.staging.example.com" }
sources:
  - openapi: specs/shop.yaml
    name: shop-api
    allow: [get_order, cancel_order]                  # operationIds
    auth: { bearer: "secret://env/SHOP_ADMIN_TOKEN" }
  - mcp: { name: orders-mcp, command: python3, args: ["-I", "servers/orders_mcp.py"], tools: [get_order] }
  - script: { name: seed-loyalty, run: "python3 seed.py", inputs: { user: string, points: int }, outputs: { balance: int }, mutating: true }
  - skill: skills/refund-policy       # listed only
policy:
  read_only_by_default: true
  mutating_requires: ["env in (local, staging)"]
  deny: ["*.delete_*"]
  confirm: ["shop-api.cancel_order"]
  ci_preapproved: ["shop-api.cancel_order"]
  audit: { sink: local-jsonl }
```

`{{env.x}}` in commands, args and URLs is filled from the active profile. Unknown keys and bad YAML are errors with file and line.

## Adapters

All tools are named `<source>.<tool>`.

- **openapi** (3.x, YAML or JSON): one tool per `operationId` in `allow:`. Path, query and JSON-body parameters become arguments. Base URL: the profile's `base_url`, else the spec's `servers`. GET/HEAD are read-only; everything else is mutating unless `x-read-only: true`. 2xx is ok. 4xx is `ok: false` with the body as result (a real answer: 404 means "no such order"). Connection failures and 5xx are `ok: false` with an error starting `environment:`. An operation with a body sends `{}` when called without arguments.
- **script**: `run:` command; arguments go to stdin as one JSON object; stdout must be one JSON object. Timeout, exit code and redacted stderr end up in the record. Tool name: `<source>.run`.
- **mcp** (stdio): spawns `command`/`args`, lists with `tools/list`, calls with `tools/call`. It first tries the stateless 2026-07-28 form (`server/discover`, protocol version and client info in each request's `_meta`) and falls back to the older `initialize` handshake. `readOnlyHint` and `destructiveHint` drive policy; no hint means mutating. `tools:` filters (globs). The step's W3C `traceparent` goes in `_meta`. A result with `isError` whose text starts with `environment:` becomes an `environment:` error (the run is blocked, not failed). Streamable HTTP (`url:`) is **not implemented**; multi round-trip (`input_required`) results are reported as errors.
- **skill**: listed only (name and description from `SKILL.md` front-matter). **Not callable yet.**

## Search

`tools search` ranks with BM25 over name, description and parameter names; `--prefer 'shop-api.*'` boosts matching tools.

## Policy

Every decision is written to the call record's `policy` field. Denied tools are neither listed nor callable.

| Rule | Effect |
|---|---|
| `deny` globs | Never listed, never called. |
| `read_only_by_default` | A mutating tool is refused unless the caller approves it (`--approve`), `ci_preapproved` lists it, or `mutating_requires` is set and met. |
| `mutating_requires: ["env in (a, b)"]` | Mutating tools only run in those environments (`env == a` and `env != a` also work). |
| `confirm` | Refused unless the caller approves the tool or `ci_preapproved` lists it. |

## Audit

Pass an audit file (`--audit`, or the run's `tools.jsonl`): one JSON line per call with time, tool, purpose, policy decision, ok, duration and redacted arguments.

## Secrets

See [Secrets](security.md#secrets).
