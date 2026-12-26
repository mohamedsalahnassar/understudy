# Fixture shop API

Fake backend for ShopFixture and `playbooks/shop-backend/`. Python 3 standard library only; state is in memory.

- `server.py` (`start.sh` / `stop.sh`, port 8790, `GET /health`), `openapi.yaml` (OpenAPI 3.1, one `operationId` per operation)
- `orders_mcp.py`: stdio MCP server with `get_order` and `get_latest_email` (read-only)
- `seed_loyalty.py`: script tool, JSON on stdin, JSON on stdout
- `test_server.py`: `python3 -m unittest test_server` (run from this folder)

Operations: `create_test_user`, `get_session`, `reset_cart`, `add_to_cart`, `get_cart`, `place_order`, `get_order`, `list_orders`, `cancel_order`,
`get_latest_email`, plus the app's `login`, `activate_session`, `app_launch` and the test-only `set_faults` (`{"get_order": 503}` or
`{"drop_orders": true}`; the body replaces the fault set, `{}` clears it) and `reset_server`.
