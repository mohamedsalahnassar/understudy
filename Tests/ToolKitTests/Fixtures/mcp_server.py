#!/usr/bin/env python3
"""Stdio MCP test server. argv[1]: "stateless" (2026-07-28 server/discover, no initialize) or "legacy" (initialize handshake)."""
import json, sys
mode = sys.argv[1] if len(sys.argv) > 1 else "legacy"
TOOLS = [
    {"name": "get_thing", "description": "Read a thing by id", "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}}, "required": ["id"]},
     "annotations": {"readOnlyHint": True}},
    {"name": "delete_thing", "description": "Delete a thing", "inputSchema": {"type": "object", "properties": {"id": {"type": "string"}}},
     "annotations": {"readOnlyHint": False, "destructiveHint": True}},
    {"name": "make_thing", "description": "Create a thing", "inputSchema": {"type": "object", "properties": {}}},
    {"name": "down", "description": "Always reports the backend is down", "inputSchema": {"type": "object"}, "annotations": {"readOnlyHint": True}},
    {"name": "echo_meta", "description": "Echo request _meta and arguments", "inputSchema": {"type": "object"}, "annotations": {"readOnlyHint": True}},
]
def text(obj, err=False): return {"isError": err, "content": [{"type": "text", "text": obj if isinstance(obj, str) else json.dumps(obj)}]}
def handle(m):
    method, p = m.get("method"), m.get("params") or {}
    if method == "server/discover":
        if mode != "stateless":
            return ("error", {"code": -32601, "message": "method not found: server/discover"})
        return ("result", {"supportedVersions": ["2026-07-28"], "capabilities": {"tools": {}}, "serverInfo": {"name": "t", "version": "1"}, "ttlMs": 1000, "cacheScope": "private", "resultType": "complete"})
    if method == "initialize":
        if mode == "stateless": return ("error", {"code": -32601, "message": "unexpected initialize"})
        return ("result", {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}}, "serverInfo": {"name": "t", "version": "1"}})
    if mode == "legacy" and "_meta" in p and "io.modelcontextprotocol/protocolVersion" in (p["_meta"] or {}):
        return ("error", {"code": -32602, "message": "legacy server got stateless meta"})
    if mode == "stateless" and (p.get("_meta") or {}).get("io.modelcontextprotocol/protocolVersion") != "2026-07-28":
        return ("error", {"code": -32022, "message": "UnsupportedProtocolVersion"})
    if method == "tools/list": return ("result", {"tools": TOOLS, "resultType": "complete", "ttlMs": 0, "cacheScope": "private"})
    if method == "tools/call":
        n, a = p.get("name"), p.get("arguments") or {}
        if n == "get_thing":
            if a.get("id") == "missing": return ("result", text({"error": "not_found", "http_status": 404}))
            return ("result", {"isError": False, "content": [{"type": "text", "text": "x"}], "structuredContent": {"id": a.get("id"), "mode": mode}})
        if n == "down": return ("result", text("environment: backend answered 503", True))
        if n == "echo_meta": return ("result", text({"meta": p.get("_meta"), "args": a, "secret_seen": a.get("token")}))
        if n == "make_thing": return ("result", text("plain failure", True))
        return ("result", text({"ok": True}))
    return ("error", {"code": -32601, "message": "method not found: " + str(method)})
for line in sys.stdin:
    line = line.strip()
    if not line: continue
    m = json.loads(line)
    if "id" not in m: continue
    kind, body = handle(m)
    sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": m["id"], kind: body}) + "\n"); sys.stdout.flush()
