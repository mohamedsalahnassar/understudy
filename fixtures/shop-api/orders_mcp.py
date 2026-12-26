#!/usr/bin/env python3
"""Tiny stdio MCP server for the fixture shop: get_order (read-only) and get_latest_email.

JSON-RPC 2.0, one JSON message per line on stdin/stdout. Standard library only.
Env: SHOP_API_URL (default http://127.0.0.1:8790), SHOP_FIXTURE_ADMIN_TOKEN (default fixture-admin-token).
Errors: an unreachable API or a 5xx answer is a tool result with isError=true whose text starts with
"environment:"; a 404 is a normal answer ({"error": "order_not_found", ...}).
"""
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request

BASE = os.environ.get("SHOP_API_URL", "http://127.0.0.1:8790").rstrip("/")
TOKEN = os.environ.get("SHOP_FIXTURE_ADMIN_TOKEN", "fixture-admin-token")
PROTOCOL = "2025-06-18"

TOOLS = [
    {"name": "get_order", "description": "Read one order from the shop backend: id, status, lines [{sku, qty}].",
     "inputSchema": {"type": "object", "properties": {"order_id": {"type": "string"}}, "required": ["order_id"]},
     "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True}},
    {"name": "get_latest_email", "description": "Latest confirmation email the shop sent, optionally for one order.",
     "inputSchema": {"type": "object", "properties": {"order_id": {"type": "string"}}},
     "annotations": {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True}},
]


def api_get(path):
    req = urllib.request.Request(BASE + path, headers={"Authorization": "Bearer " + TOKEN})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status, json.loads(r.read() or b"{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read() or b"{}")
        except ValueError:
            return e.code, {}


def call_tool(name, args):
    if name == "get_order":
        path = "/orders/" + urllib.parse.quote(str(args.get("order_id", "")), safe="")
    elif name == "get_latest_email":
        path = "/emails/latest" + ("?order_id=" + urllib.parse.quote(str(args["order_id"])) if args.get("order_id") else "")
    else:
        return {"isError": True, "content": [{"type": "text", "text": f"unknown tool {name}"}]}
    try:
        status, body = api_get(path)
    except (urllib.error.URLError, OSError) as e:
        return {"isError": True, "content": [{"type": "text", "text": f"environment: shop API unreachable ({e})"}]}
    if status >= 500:
        return {"isError": True, "content": [{"type": "text", "text": f"environment: shop API answered {status}"}]}
    if status >= 400:
        body = {"error": body.get("error", "error"), "http_status": status, "message": body.get("message", "")}
    return {"isError": False, "content": [{"type": "text", "text": json.dumps(body)}], "structuredContent": body}


def handle(msg):
    method, mid, params = msg.get("method"), msg.get("id"), msg.get("params") or {}
    if method == "initialize":
        return {"protocolVersion": params.get("protocolVersion", PROTOCOL), "capabilities": {"tools": {}},
                "serverInfo": {"name": "orders-mcp", "version": "1.0"}}
    if method == "ping":
        return {}
    if method == "tools/list":
        return {"tools": TOOLS}
    if method == "tools/call":
        return call_tool(params.get("name"), params.get("arguments") or {})
    if mid is None:
        return None  # notification
    raise KeyError(method)


def main():
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            continue
        try:
            result = handle(msg)
        except KeyError as e:
            out = {"jsonrpc": "2.0", "id": msg.get("id"), "error": {"code": -32601, "message": f"method not found: {e}"}}
        else:
            if msg.get("id") is None:
                continue
            out = {"jsonrpc": "2.0", "id": msg["id"], "result": result}
        sys.stdout.write(json.dumps(out) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
