#!/usr/bin/env python3
"""Fixture shop API for the ShopFixture app and the backend-validation playbooks.

Python 3 standard library only. In-memory state, JSON over HTTP, bearer token per test user.
Everything here is fake: tokens, cards and emails never leave this process.

    python3 server.py [--host 127.0.0.1] [--port 8790]

Auth: `Authorization: Bearer <user token>` acts as that user. `Authorization: Bearer <admin token>`
(env SHOP_FIXTURE_ADMIN_TOKEN, default "fixture-admin-token") is the test harness: it may name a user
with `user` (id, query or body) and otherwise acts as the most recently created test user.
"""
import argparse
import json
import os
import random
import re
import secrets
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import socketserver
from urllib.parse import parse_qs, urlparse

PRODUCTS = {  # sku -> (name, price in dollars)
    "SKU-MUG-01": ("Mug", 12),
    "SKU-NOTEBOOK-01": ("Notebook", 7),
    "SKU-BACKPACK-01": ("Backpack", 45),
}
ADMIN_TOKEN = os.environ.get("SHOP_FIXTURE_ADMIN_TOKEN", "fixture-admin-token")
LOCK = threading.RLock()


class State:
    def __init__(self):
        self.users = {}      # id -> dict
        self.carts = {}      # user id -> {sku: qty}
        self.orders = {}     # order id -> dict
        self.emails = []     # dicts
        self.faults = {}     # operation name -> http status, "drop_orders" -> bool
        self.current = None  # user id the app reports as signed in
        self.next_user = 1


S = State()


def reset_state():
    global S
    S = State()


class ApiError(Exception):
    def __init__(self, status, code, message=None):
        super().__init__(message or code)
        self.status, self.code, self.message = status, code, message or code


def new_user(role="retail", email=None):
    uid = f"u{S.next_user}"
    S.next_user += 1
    user = {"id": uid, "email": email or f"{role}-{uid}@example.test", "role": role,
            "token": "tok_" + secrets.token_hex(8)}
    S.users[uid] = user
    S.carts[uid] = {}
    return user


def public_user(u):
    return {"id": u["id"], "email": u["email"], "role": u["role"]}


def cart_view(uid):
    items = [{"sku": s, "qty": q} for s, q in S.carts.get(uid, {}).items() if q > 0]
    return {"count": sum(i["qty"] for i in items), "items": items}


def order_view(o):
    return {"id": o["id"], "status": o["status"], "lines": o["lines"], "total": o["total"],
            "user": o["user"], "card_last4": o.get("card_last4")}


class Handler(BaseHTTPRequestHandler):
    server_version = "ShopFixture/1"
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    # ---- plumbing
    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        if not n:
            return {}
        raw = self.rfile.read(n)
        try:
            v = json.loads(raw)
        except ValueError:
            raise ApiError(400, "bad_json")
        if not isinstance(v, dict):
            raise ApiError(400, "bad_json", "body must be an object")
        return v

    def send(self, status, payload):
        data = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def auth(self, q, b):
        h = self.headers.get("Authorization", "")
        tok = h[7:].strip() if h.lower().startswith("bearer ") else ((q.get("token") or [None])[0] or b.get("token"))
        if not tok:
            raise ApiError(401, "unauthorized", "missing bearer token")
        if tok == ADMIN_TOKEN:
            return "admin", None
        for u in S.users.values():
            if u["token"] == tok:
                return "user", u
        raise ApiError(401, "unauthorized", "unknown token")

    def acting_user(self, q, b):
        kind, u = self.auth(q, b)
        if kind == "user":
            return u
        uid = (q.get("user") or [b.get("user")])[0] if (q.get("user") or b.get("user")) else None
        if uid:
            if uid not in S.users:
                raise ApiError(404, "no_such_user")
            return S.users[uid]
        if not S.users:
            raise ApiError(409, "no_user", "no test user exists yet")
        return list(S.users.values())[-1]

    def fault(self, op):
        code = S.faults.get(op)
        if isinstance(code, int) and not isinstance(code, bool) and code:
            raise ApiError(code, "injected_fault", f"fault injected for {op}")

    # ---- dispatch
    def dispatch(self, method):
        u = urlparse(self.path)
        q = parse_qs(u.query)
        path = u.path.rstrip("/") or "/"
        try:
            with LOCK:
                b = self.body() if method in ("POST", "PUT", "DELETE") else {}
                status, payload = self.route(method, path, q, b)
        except ApiError as e:
            status, payload = e.status, {"error": e.code, "message": e.message}
        self.send(status, payload)

    do_GET = lambda self: self.dispatch("GET")
    do_POST = lambda self: self.dispatch("POST")
    do_DELETE = lambda self: self.dispatch("DELETE")

    def route(self, m, p, q, b):
        if (m, p) == ("GET", "/health"):
            return 200, {"ok": True, "time": int(time.time())}
        if (m, p) == ("POST", "/_reset"):
            reset_state()
            return 200, {"ok": True}
        if (m, p) == ("POST", "/_faults"):  # replaces the whole fault set; {} clears it
            for k, v in b.items():
                if not (isinstance(v, bool) or (isinstance(v, int) and 400 <= v <= 599)):
                    raise ApiError(400, "bad_fault", f"{k}: use true/false or an HTTP status 4xx/5xx")
            S.faults = {k: v for k, v in b.items() if v}
            return 200, {"faults": S.faults}
        if (m, p) == ("GET", "/_faults"):
            return 200, {"faults": S.faults}
        if (m, p) == ("POST", "/test-users"):
            self.auth(q, b)
            self.fault("create_test_user")
            user = new_user(b.get("role") or "retail", b.get("email"))
            return 201, {**public_user(user), "token": user["token"]}
        if (m, p) == ("POST", "/login"):  # what the app's sign-in form calls
            self.fault("login")
            if b.get("email") != "ada@example.com" or b.get("password") != "secret123":
                raise ApiError(401, "bad_credentials")
            user = next((x for x in S.users.values() if x["email"] == "ada@example.com"), None) or new_user("retail", "ada@example.com")
            S.current = user["id"]
            return 200, {**public_user(user), "token": user["token"]}
        if (m, p) == ("POST", "/app/launch"):  # the app says it started without a session
            S.current = None
            return 200, {"ok": True}
        if (m, p) == ("POST", "/session"):  # deep link / launch token: the app activates its session
            kind, user = self.auth(q, b)
            if kind != "user":
                raise ApiError(400, "need_user_token")
            S.current = user["id"]
            return 200, {"logged_in": True, "user": public_user(user)}
        if (m, p) == ("GET", "/session"):
            self.fault("get_session")
            kind, user = self.auth(q, b)
            uid = user["id"] if kind == "user" else S.current
            if uid is None or (kind == "user" and S.current != uid):
                return 200, {"logged_in": False, "user": None}
            return 200, {"logged_in": True, "user": public_user(S.users[uid])}
        if (m, p) == ("POST", "/cart/reset"):
            self.fault("reset_cart")
            user = self.acting_user(q, b)
            S.carts[user["id"]] = {}
            return 200, cart_view(user["id"])
        if (m, p) == ("POST", "/cart/items"):
            self.fault("add_to_cart")
            user = self.acting_user(q, b)
            sku = b.get("sku")
            if sku not in PRODUCTS:
                raise ApiError(400, "unknown_sku", f"unknown sku {sku}")
            qty = b.get("qty", 1)
            if not isinstance(qty, int) or qty < 1:
                raise ApiError(400, "bad_qty")
            S.carts[user["id"]][sku] = S.carts[user["id"]].get(sku, 0) + qty
            return 200, cart_view(user["id"])
        if (m, p) == ("GET", "/cart"):
            self.fault("get_cart")
            return 200, cart_view(self.acting_user(q, b)["id"])
        if (m, p) == ("POST", "/orders"):
            self.fault("place_order")
            user = self.acting_user(q, b)
            lines = b.get("lines")
            if lines is None:
                lines = cart_view(user["id"])["items"]
            lines = [{"sku": l.get("sku"), "qty": int(l.get("qty", 1))} for l in lines]
            if not lines or any(l["sku"] not in PRODUCTS for l in lines):
                raise ApiError(400, "empty_or_unknown_lines")
            oid = "A-%08d" % random.randint(0, 99999999)
            while oid in S.orders:
                oid = "A-%08d" % random.randint(0, 99999999)
            card = re.sub(r"\D", "", str(b.get("card") or ""))
            order = {"id": oid, "status": "PAID", "lines": lines, "user": user["id"],
                     "total": sum(PRODUCTS[l["sku"]][1] * l["qty"] for l in lines),
                     "card_last4": card[-4:] or None}  # the full number is never stored
            S.carts[user["id"]] = {}
            if S.faults.get("drop_orders") is True:  # the app is told "ok", the backend keeps nothing
                return 201, order_view(order)
            S.orders[oid] = order
            S.emails.append({"order_id": oid, "to": user["email"], "subject": f"Your order {oid}",
                             "body": f"Thanks! Order {oid} is confirmed. Total ${order['total']}.00"})
            return 201, order_view(order)
        if (m, p) == ("GET", "/orders"):
            self.fault("list_orders")
            kind, user = self.auth(q, b)
            want = user["id"] if kind == "user" else (q.get("user") or [None])[0]
            return 200, {"orders": [order_view(o) for o in S.orders.values() if want in (None, o["user"])]}
        if (m, p) == ("GET", "/emails/latest"):
            self.fault("get_latest_email")
            kind, user = self.auth(q, b)
            oid = (q.get("order_id") or [None])[0]
            mails = [e for e in S.emails if (oid is None or e["order_id"] == oid)
                     and (kind == "admin" or S.orders[e["order_id"]]["user"] == user["id"])]
            if not mails:
                raise ApiError(404, "no_email")
            return 200, mails[-1]
        mo = re.fullmatch(r"/orders/([^/]+)(/cancel)?", p)
        if mo:
            oid, cancel = mo.group(1), bool(mo.group(2))
            if (m, cancel) == ("GET", False):
                self.fault("get_order")
            elif (m, cancel) == ("POST", True):
                self.fault("cancel_order")
            else:
                raise ApiError(405, "method_not_allowed")
            kind, user = self.auth(q, b)
            o = S.orders.get(oid)
            if not o or (kind == "user" and o["user"] != user["id"]):
                raise ApiError(404, "order_not_found", f"no order {oid}")
            if cancel:
                o["status"] = "CANCELLED"
            return 200, order_view(o)
        raise ApiError(404, "not_found", f"{m} {p}")


class Server(ThreadingHTTPServer):
    def server_bind(self):   # not HTTPServer's own: it looks up this machine's name, which takes many seconds on some networks
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


def make_server(host="127.0.0.1", port=8790):
    return Server((host, port), Handler)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--port", type=int, default=8790)
    a = ap.parse_args()
    srv = make_server(a.host, a.port)
    print(f"shop-api listening on http://{a.host}:{a.port}", flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
