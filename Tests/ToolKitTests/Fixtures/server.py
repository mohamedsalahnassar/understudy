#!/usr/bin/env python3
"""Tiny HTTP fixture for ToolKit tests. Prints its port on the first line of stdout."""
import json, sys
import socketserver
from http.server import BaseHTTPRequestHandler, HTTPServer
from urllib.parse import urlparse, parse_qs

class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def reply(self, code, obj):
        data = json.dumps(obj).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def handle_any(self):
        u = urlparse(self.path); q = parse_qs(u.query)
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n).decode() if n else ""
        body = json.loads(raw) if raw else None
        parts = [p for p in u.path.split("/") if p]
        auth = self.headers.get("Authorization")
        if parts[:1] == ["orders"] and len(parts) == 2 and self.command == "GET":
            if parts[1] == "missing": return self.reply(404, {"error": "no such order"})
            return self.reply(200, {"id": parts[1], "status": "PAID", "auth": auth})
        if parts[:1] == ["orders"] and len(parts) == 2 and self.command == "DELETE":
            return self.reply(200, {"cancelled": parts[1]})
        if parts[:1] == ["carts"] and len(parts) == 3 and self.command == "POST":
            return self.reply(201, {"cart": parts[1], "query": q, "body": body, "method": self.command,
                                    "traceparent": self.headers.get("traceparent")})
        if parts == ["faults"]: return self.reply(200, {"body": body, "ctype": self.headers.get("Content-Type")})
        if parts == ["down"]: return self.reply(503, {"error": "maintenance"})
        if parts == ["whoami"]: return self.reply(200, {"authorization": auth, "echo": q.get("v", [None])[0]})
        if parts == ["search"]: return self.reply(200, {"tags": q.get("tag", [])})
        if parts[:1] == ["account"]: return self.reply(200, {"deleted": True})
        self.reply(404, {"error": "no route"})
    do_GET = do_POST = do_DELETE = do_PUT = handle_any

class Server(HTTPServer):
    def server_bind(self):   # not HTTPServer's own: it looks up this machine's name, which takes many seconds on some networks
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]


srv = Server(("127.0.0.1", 0), H)
print(srv.server_address[1], flush=True)
srv.serve_forever()
