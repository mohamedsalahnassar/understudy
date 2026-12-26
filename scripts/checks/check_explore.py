"""A17: the way of an exploring agent on ShopFixture, with no model: walk a case, be refused a forbidden control, approve
over the review page, write the playbook, and see it replayed. Usage: check_explore.py <cli> <project> <ios device or ''>"""
import json
import pathlib
import re
import subprocess
import sys
import urllib.request

cli, project, device = sys.argv[1], pathlib.Path(sys.argv[2]), sys.argv[3]
server = subprocess.Popen([cli, "mcp", "--explore", "--no-browser", "--project", str(project)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
count = 0


def rpc(method, params):
    global count
    count += 1
    server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": count, "method": method, "params": params}) + "\n")
    server.stdin.flush()
    for line in server.stdout:
        answer = json.loads(line)
        if answer.get("id") == count:
            return answer
    sys.exit("the server ended")


def tool(name, **arguments):
    result = rpc("tools/call", {"name": name, "arguments": arguments}).get("result", {})
    text = "\n".join(c.get("text", "") for c in result.get("content", []))
    print(f"--- {name} {json.dumps(arguments)[:160]}\n{text[:600]}")
    return text, bool(result.get("isError"))


def expect(ok, what):
    if not ok:
        server.kill()
        sys.exit("expected: " + what)


rpc("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "acceptance", "version": "1"}})
start = dict(app="dev.fixture.shop", platform="ios", **({"device": device} if device else {}))
sign_in = ['I enter "${username}" into the "Email" field', 'I enter "${password}" into the "Password" field', 'I tap "Log in"']

text, error = tool("open_app", **start)
expect(not error, "the app opens")
text, _ = tool("do_steps", steps=sign_in + ['I tap "Settings"', 'I tap "Delete account"'])
expect("blocked by safety rule" in text, "the forbidden control is refused")

tool("open_app", **start)
text, _ = tool("do_steps", steps=sign_in + ['I tap "Mug"', 'I tap "Add to cart"', 'I should see "Added to cart"'])
expect("FAILED" not in text, "every step works")
text, error = tool("save_case", title="Add a mug to the cart", area="Cart", kind="main", priority=1, why="Buying starts here", expected="The app says it was added")
expect(not error, "the case is saved")
text, error = tool("write_playbook", case_id="C1")
expect(error, "a case nobody approved is not written")

text, _ = tool("review_cases", summary="acceptance", wait_seconds=0)
page = re.search(r"(http://127\.0\.0\.1:\d+)/(\?t=\w+)", text)
expect(page, "a link to the review")
for path, body in (("/case", {"id": "C1", "decision": "approved"}), ("/done", {})):
    urllib.request.urlopen(urllib.request.Request(page[1] + path + page[2], data=json.dumps(body).encode())).read()
tool("review_cases")
text, error = tool("write_playbook", case_id="C1")
server.stdin.close()
server.wait(20)
case = json.loads(next(project.glob(".understudy/explore/*/cases.json")).read_text())["cases"][0]
expect(not error and case["result"]["passed"], "the playbook passes from a clean start without a model")
records = [json.loads(line) for f in project.glob(".understudy/explore/*/guard.jsonl") for line in f.read_text().splitlines()]
expect(any(r["decision"] == "denied" for r in records), "a denied record in guard.jsonl")
password = "secret123"
leaks = [str(f) for f in project.rglob("*") if f.is_file() and password.encode() in f.read_bytes()]
expect(not leaks, f"the password in no file, found in {leaks}")
print("written:", case["result"]["playbook"])
