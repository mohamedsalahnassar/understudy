import json
import os
import subprocess
import sys
import threading
import unittest
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import server  # noqa: E402

ADMIN = server.ADMIN_TOKEN


def call(base, method, path, body=None, token=ADMIN):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(base + path, data=data, method=method)
    if data is not None:
        req.add_header("Content-Type", "application/json")
    if token:
        req.add_header("Authorization", "Bearer " + token)
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        finally:
            e.close()


class ApiTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv = server.make_server("127.0.0.1", 0)
        cls.base = f"http://127.0.0.1:{cls.srv.server_address[1]}"
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()

    def setUp(self):
        call(self.base, "POST", "/_reset", {}, token=None)

    def c(self, *a, **k):
        return call(self.base, *a, **k)

    def user(self, role="retail"):
        st, u = self.c("POST", "/test-users", {"role": role})
        self.assertEqual(st, 201)
        return u

    def test_health_needs_no_auth(self):
        self.assertEqual(self.c("GET", "/health", token=None)[0], 200)

    def test_create_test_user(self):
        u = self.user("retail")
        self.assertEqual(u["role"], "retail")
        self.assertTrue(u["token"].startswith("tok_"))
        self.assertIn("@", u["email"])

    def test_auth_required_and_rejects_unknown_token(self):
        self.assertEqual(self.c("GET", "/cart", token=None)[0], 401)
        self.assertEqual(self.c("GET", "/cart", token="nope")[0], 401)

    def test_session_by_token_and_current(self):
        u = self.user()
        self.assertEqual(self.c("GET", "/session")[1], {"logged_in": False, "user": None})
        self.assertEqual(self.c("GET", "/session", token=u["token"])[1]["logged_in"], False)
        st, s = self.c("POST", "/session", {}, token=u["token"])
        self.assertEqual((st, s["logged_in"]), (200, True))
        self.assertEqual(self.c("GET", "/session")[1]["user"]["id"], u["id"])
        self.assertEqual(self.c("GET", "/session", token=u["token"])[1]["logged_in"], True)
        self.c("POST", "/app/launch", {}, token=None)
        self.assertEqual(self.c("GET", "/session")[1]["logged_in"], False)

    def test_login_with_fixture_account(self):
        self.assertEqual(self.c("POST", "/login", {"email": "ada@example.com", "password": "x"}, token=None)[0], 401)
        st, u = self.c("POST", "/login", {"email": "ada@example.com", "password": "secret123"}, token=None)
        self.assertEqual(st, 200)
        self.assertEqual(self.c("GET", "/session")[1]["logged_in"], True)
        self.assertEqual(self.c("GET", "/cart", token=u["token"])[1]["count"], 0)

    def test_cart(self):
        u = self.user()
        self.assertEqual(self.c("GET", "/cart")[1], {"count": 0, "items": []})
        st, cart = self.c("POST", "/cart/items", {"sku": "SKU-MUG-01"})
        self.assertEqual((st, cart["count"]), (200, 1))
        self.c("POST", "/cart/items", {"sku": "SKU-MUG-01", "qty": 2}, token=u["token"])
        self.assertEqual(self.c("GET", "/cart")[1], {"count": 3, "items": [{"sku": "SKU-MUG-01", "qty": 3}]})
        self.assertEqual(self.c("POST", "/cart/items", {"sku": "NOPE"})[0], 400)
        self.assertEqual(self.c("POST", "/cart/reset", {})[1]["count"], 0)

    def test_carts_are_per_user(self):
        a, b = self.user(), self.user()
        self.c("POST", "/cart/items", {"sku": "SKU-MUG-01"}, token=a["token"])
        self.assertEqual(self.c("GET", "/cart", token=b["token"])[1]["count"], 0)
        self.assertEqual(self.c("GET", f"/cart?user={a['id']}")[1]["count"], 1)

    def test_no_user_is_409(self):
        self.assertEqual(self.c("GET", "/cart")[0], 409)

    def test_order_lifecycle(self):
        u = self.user()
        self.c("POST", "/cart/items", {"sku": "SKU-MUG-01"})
        st, o = self.c("POST", "/orders", {"card": "4242424242424242"}, token=u["token"])
        self.assertEqual(st, 201)
        self.assertRegex(o["id"], r"^A-\d{8}$")
        self.assertEqual(o["card_last4"], "4242")
        self.assertNotIn("4242424242424242", json.dumps(self.c("GET", "/orders")[1]))
        self.assertEqual(self.c("GET", "/cart", token=u["token"])[1]["count"], 0)
        st, got = self.c("GET", "/orders/" + o["id"])
        self.assertEqual((st, got["status"], got["lines"]), (200, "PAID", [{"sku": "SKU-MUG-01", "qty": 1}]))
        self.assertEqual(len(self.c("GET", "/orders")[1]["orders"]), 1)
        mail = self.c("GET", "/emails/latest?order_id=" + o["id"])[1]
        self.assertIn(o["id"], mail["subject"])
        st, c = self.c("POST", f"/orders/{o['id']}/cancel", {})
        self.assertEqual((st, c["status"]), (200, "CANCELLED"))
        self.assertEqual(self.c("GET", "/orders/" + o["id"])[1]["status"], "CANCELLED")

    def test_unknown_order_is_404(self):
        self.user()
        self.assertEqual(self.c("GET", "/orders/A-00000000")[0], 404)
        self.assertEqual(self.c("POST", "/orders/A-00000000/cancel", {})[0], 404)
        self.assertEqual(self.c("GET", "/emails/latest")[0], 404)

    def test_users_cannot_read_each_others_orders(self):
        a, b = self.user(), self.user()
        o = self.c("POST", "/orders", {"lines": [{"sku": "SKU-MUG-01", "qty": 1}]}, token=a["token"])[1]
        self.assertEqual(self.c("GET", "/orders/" + o["id"], token=b["token"])[0], 404)
        self.assertEqual(self.c("GET", "/orders/" + o["id"], token=a["token"])[0], 200)

    def test_empty_order_rejected(self):
        self.user()
        self.assertEqual(self.c("POST", "/orders", {})[0], 400)

    def test_fault_get_order_503(self):
        self.user()
        o = self.c("POST", "/orders", {"lines": [{"sku": "SKU-MUG-01", "qty": 1}]})[1]
        self.assertEqual(self.c("POST", "/_faults", {"get_order": 503}, token=None)[1], {"faults": {"get_order": 503}})
        self.assertEqual(self.c("GET", "/orders/" + o["id"])[0], 503)
        self.assertEqual(self.c("GET", "/cart")[0], 200)
        self.c("POST", "/_faults", {}, token=None)
        self.assertEqual(self.c("GET", "/orders/" + o["id"])[0], 200)

    def test_fault_drop_orders(self):
        self.user()
        self.c("POST", "/_faults", {"drop_orders": True}, token=None)
        st, o = self.c("POST", "/orders", {"lines": [{"sku": "SKU-MUG-01", "qty": 1}]})
        self.assertEqual(st, 201)
        self.assertEqual(self.c("GET", "/orders/" + o["id"])[0], 404)
        self.assertEqual(self.c("GET", "/orders")[1], {"orders": []})

    def test_bad_fault_rejected_and_reset_clears(self):
        self.assertEqual(self.c("POST", "/_faults", {"get_order": "x"}, token=None)[0], 400)
        self.c("POST", "/_faults", {"get_order": 500}, token=None)
        self.c("POST", "/_reset", {}, token=None)
        self.assertEqual(self.c("GET", "/_faults", token=None)[1], {"faults": {}})

    def test_openapi_lists_every_operation(self):
        with open(os.path.join(HERE, "openapi.yaml")) as fh:
            text = fh.read()
        for op in ["create_test_user", "get_session", "reset_cart", "add_to_cart", "get_cart", "place_order",
                   "get_order", "list_orders", "cancel_order", "set_faults", "reset_server"]:
            self.assertIn(f"operationId: {op}", text)


class McpTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.srv = server.make_server("127.0.0.1", 0)
        cls.url = f"http://127.0.0.1:{cls.srv.server_address[1]}"
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()

    def setUp(self):
        call(self.url, "POST", "/_reset", {}, token=None)

    def rpc(self, messages, url=None):
        env = dict(os.environ, SHOP_API_URL=url or self.url, SHOP_FIXTURE_ADMIN_TOKEN=ADMIN)
        p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "orders_mcp.py")], input="\n".join(json.dumps(m) for m in messages) + "\n",
                           capture_output=True, text=True, env=env, timeout=20)
        return [json.loads(l) for l in p.stdout.splitlines() if l.strip()]

    def test_handshake_list_and_calls(self):
        call(self.url, "POST", "/test-users", {"role": "retail"})
        o = call(self.url, "POST", "/orders", {"lines": [{"sku": "SKU-MUG-01", "qty": 2}]})[1]
        out = self.rpc([
            {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "get_order", "arguments": {"order_id": o["id"]}}},
            {"jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": {"name": "get_order", "arguments": {"order_id": "A-00000000"}}},
            {"jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": {"name": "get_latest_email", "arguments": {"order_id": o["id"]}}},
            {"jsonrpc": "2.0", "id": 6, "method": "nope"},
        ])
        by = {m["id"]: m for m in out}
        self.assertEqual(len(out), 6)  # the notification gets no answer
        self.assertEqual(by[1]["result"]["serverInfo"]["name"], "orders-mcp")
        tools = {t["name"]: t for t in by[2]["result"]["tools"]}
        self.assertEqual(set(tools), {"get_order", "get_latest_email"})
        self.assertTrue(tools["get_order"]["annotations"]["readOnlyHint"])
        got = json.loads(by[3]["result"]["content"][0]["text"])
        self.assertEqual((got["status"], got["lines"]), ("PAID", [{"sku": "SKU-MUG-01", "qty": 2}]))
        self.assertFalse(by[4]["result"]["isError"])
        self.assertEqual(json.loads(by[4]["result"]["content"][0]["text"])["http_status"], 404)
        self.assertIn(o["id"], json.loads(by[5]["result"]["content"][0]["text"])["subject"])
        self.assertEqual(by[6]["error"]["code"], -32601)

    def test_503_and_unreachable_are_environment_errors(self):
        call(self.url, "POST", "/test-users", {"role": "retail"})
        o = call(self.url, "POST", "/orders", {"lines": [{"sku": "SKU-MUG-01", "qty": 1}]})[1]
        call(self.url, "POST", "/_faults", {"get_order": 503}, token=None)
        msg = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "get_order", "arguments": {"order_id": o["id"]}}}
        r = self.rpc([msg])[0]["result"]
        self.assertTrue(r["isError"])
        self.assertTrue(r["content"][0]["text"].startswith("environment:"))
        r = self.rpc([msg], url="http://127.0.0.1:1")[0]["result"]
        self.assertTrue(r["isError"] and r["content"][0]["text"].startswith("environment:"))


class ScriptTests(unittest.TestCase):
    def test_seed_loyalty(self):
        p = subprocess.run([sys.executable, "-I", os.path.join(HERE, "seed_loyalty.py")], input='{"user":"u1","points":50}',
                           capture_output=True, text=True, timeout=10)
        self.assertEqual(json.loads(p.stdout), {"user": "u1", "balance": 150})


if __name__ == "__main__":
    unittest.main()
