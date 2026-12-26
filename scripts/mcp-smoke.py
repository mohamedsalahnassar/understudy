#!/usr/bin/env python3
"""Speaks MCP over stdio to `<cli> mcp`: lists the tools, then runs a playbook on the simulator.

  scripts/device-lock.sh scripts/mcp-smoke.py [playbook]
    --server <path>   the command line to test (default: .build/release/understudy)
    --legacy          start with the `initialize` handshake of older clients instead of protocol 2026-07-28
    --no-run          only the tools that need no device
    --cancel          cancel the run after its second step and check that the server stays usable
    --platform <p>    ios (default) or android; with android and no --device, the first booted emulator is used
    --device <id>     simulator UDID or Android serial passed to run_playbook
Exits 0 when everything answered as expected and the run passed.
"""
import argparse, json, os, pathlib, queue, subprocess, sys, threading, time

ROOT = pathlib.Path(__file__).resolve().parent.parent
BRAND = json.loads((ROOT / "config/brand.json").read_text())
MODERN = "2026-07-28"


class Client:
    def __init__(self, server, legacy):
        self.legacy, self.next_id, self.inbox = legacy, 0, queue.Queue()
        self.proc = subprocess.Popen([server, "mcp", "--project", str(ROOT)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for line in self.proc.stdout:
            self.inbox.put(json.loads(line))     # anything that is not a message is an error
        self.inbox.put(None)

    def send(self, message):
        self.proc.stdin.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
        self.proc.stdin.flush()

    def start(self, method, params=None, progress=False):
        self.next_id += 1
        params, meta = dict(params or {}), {}
        if not self.legacy:
            meta = {"io.modelcontextprotocol/protocolVersion": MODERN, "io.modelcontextprotocol/clientCapabilities": {},
                    "io.modelcontextprotocol/clientInfo": {"name": "mcp-smoke", "version": "1"}}
        if progress:
            meta["progressToken"] = f"p{self.next_id}"
        if meta:
            params["_meta"] = meta
        self.send({"id": self.next_id, "method": method, "params": params})
        return self.next_id

    def receive(self, timeout):
        m = self.inbox.get(timeout=timeout)
        assert m is not None, "the server went away"
        return m

    def request(self, method, params=None, timeout=60, on_progress=None):
        rid = self.start(method, params, progress=on_progress is not None)
        while True:
            m = self.receive(timeout)
            if m.get("id") == rid:
                assert "error" not in m, m
                return m["result"]
            assert m.get("method") == "notifications/progress", m
            if on_progress:
                on_progress(m["params"])

    def tool(self, name, arguments=None, **kw):
        r = self.request("tools/call", {"name": name, "arguments": arguments or {}}, **kw)
        assert not r["isError"], r["content"]
        return r["structuredContent"]

    def close(self):
        self.proc.stdin.close()
        return self.proc.wait(timeout=15)


def main():
    a = argparse.ArgumentParser()
    a.add_argument("playbook", nargs="?", default="playbooks/wdio/login.feature.md")
    a.add_argument("--server", default=str(ROOT / f".build/release/{BRAND['cliName']}"))
    a.add_argument("--platform", default="ios", choices=["ios", "android"])
    a.add_argument("--device")
    for flag in ("--legacy", "--no-run", "--cancel"):
        a.add_argument(flag, action="store_true")
    o = a.parse_args()
    c = Client(os.path.abspath(o.server), o.legacy)
    target = {"platform": o.platform, **({"device": o.device} if o.device else {})}

    if o.legacy:
        r = c.request("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "mcp-smoke", "version": "1"}})
        c.send({"method": "notifications/initialized"})
        print("initialize:", r["protocolVersion"], r["serverInfo"])
    else:
        r = c.request("server/discover")
        print("discover:", r["supportedVersions"], r["_meta"]["io.modelcontextprotocol/serverInfo"])

    tools = [t["name"] for t in c.request("tools/list")["tools"]]
    print("tools:", ", ".join(tools))
    assert set(tools) == {"list_playbooks", "validate_playbook", "run_playbook", "get_run", "list_runs", "list_proposals", "import_tests", "doctor"}
    print("list_playbooks:", len(c.tool("list_playbooks")["playbooks"]), "playbooks")
    v = c.tool("validate_playbook", {"path": o.playbook})
    assert v["valid"], v
    print("validate_playbook:", v["path"], "is valid")
    d = c.tool("doctor", timeout=180)
    print("doctor: ready =", d["ready"], "|", "; ".join(f"{p['name']}: {p['detail']}" for p in d["platforms"]))

    if o.cancel:
        rid, steps = c.start("tools/call", {"name": "run_playbook", "arguments": {"path": o.playbook, "policy": "offline", **target}}, progress=True), 0
        while steps < 2:
            m = c.receive(120)
            assert m.get("method") == "notifications/progress", m
            steps += 1
        c.send({"method": "notifications/cancelled", "params": {"requestId": rid, "reason": "smoke test"}})
        t = time.time()
        newest = None
        while time.time() - t < 60:              # the request gets no answer; its run still writes a result
            newest = c.tool("list_runs", {"limit": 1})["runs"][0]
            if newest["status"] != "unfinished":
                break
            time.sleep(0.5)
        print(f"cancelled after {steps} steps; {time.time() - t:.1f} s later the run is recorded as: {newest['status']}")
        assert newest["status"] == "error", newest
    elif not o.no_run:
        seen = []

        def progress(p):
            assert not seen or p["progress"] > seen[-1]
            seen.append(p["progress"])
            print(f"  {p['progress']}/{p['total']} {p['message']}")

        t = time.time()
        r = c.tool("run_playbook", {"path": o.playbook, "policy": "offline", **target}, timeout=600, on_progress=progress)
        print(f"run_playbook: {r['status']} in {time.time() - t:.1f} s, model calls {r['modelCalls']}, {r['id']}")
        for name, path in r["reports"].items():
            assert os.path.exists(path), path
        print("  report:", r["reports"]["html"])
        assert r["status"] == "passed", r
        assert len(seen) == sum(len(s["steps"]) for s in r["scenarios"])
        assert c.tool("get_run", {"id": r["id"]}) == r
        assert c.tool("list_runs", {"limit": 1})["runs"][0]["id"] == r["id"]
        print("get_run, list_runs: agree")
    code = c.close()
    print("server exit code:", code)
    assert code == 0


if __name__ == "__main__":
    main()
