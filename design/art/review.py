#!/usr/bin/env python3
"""Makes a real review page of ShopFixture for the README picture, with no model: the cases are walked in the simulator as an agent would.
Prints the folder of the exploration. Build the app first (fixtures/apps/build.sh); run it under scripts/device-lock.sh.
  review.py <simulator udid> <empty folder>"""
import json, os, pathlib, subprocess, sys
ROOT = pathlib.Path(__file__).resolve().parents[2]
udid, project = sys.argv[1], pathlib.Path(sys.argv[2])
(project / ".suite").mkdir(parents=True, exist_ok=True)
(project / ".suite/discovery.yaml").write_text((ROOT / "playbooks/shop-backend/.suite/discovery.yaml").read_text().replace("\nmodelPolicy: local", "\nmodelPolicy: auto"))
env = dict(os.environ, SHOP_FIXTURE_RETAIL_PASSWORD="secret123", UNDERSTUDY_APP_UNDER_TEST=str(ROOT / "fixtures/apps/build/ShopFixture.app"))
server = subprocess.Popen([ROOT / ".build/release/understudy", "mcp", "--explore", "--no-browser", "--project", str(project)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, env=env)
count = 0


def rpc(method, params):
    global count
    count += 1
    server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": count, "method": method, "params": params}) + "\n"); server.stdin.flush()
    for line in server.stdout:
        answer = json.loads(line)
        if answer.get("id") == count: return answer
    sys.exit("the server ended")


def tool(name, **arguments):
    r = rpc("tools/call", {"name": name, "arguments": arguments}).get("result", {})
    text = "\n".join(c.get("text", "") for c in r.get("content", []))
    print(f"--- {name}\n{text[:700]}")
    return text


rpc("initialize", {"protocolVersion": "2025-11-25", "capabilities": {}, "clientInfo": {"name": "demo", "version": "1"}})
sign_in = ['I enter "${username}" into the "Email" field', 'I enter "${password}" into the "Password" field', 'I tap "Log in"']
cases = [
    (sign_in + ['I tap "Mug"', 'I tap "Add to cart"', 'I tap "Cart"', 'I should see "Total: $12.00"'],
     dict(title="Add a mug to the cart", area="Cart", kind="main", priority=1, why="Every order starts here.", expected="The cart shows the mug and a total of $12.00.")),
    (sign_in + ['I tap "Cart"', 'I should see "Your cart is empty"'],
     dict(title="Open the cart before adding anything", area="Cart", kind="empty", priority=2, why="Empty screens are easy to break and seldom looked at.", expected="The app says that the cart is empty.")),
    (['I enter "ada@example.com" into the "Email" field', 'I enter "not-the-password" into the "Password" field', 'I tap "Log in"', 'I should see "Wrong email or password"'],
     dict(title="Log in with a wrong password", area="Login", kind="invalid", priority=1, why="People mistype their password every day.", expected="The app stays on the login screen and says the email or password is wrong.",
          doubts=["Should the account be locked after several attempts? I did not try."])),
]
for steps, case in cases:
    tool("open_app", app="dev.fixture.shop", platform="ios", device=udid)
    tool("do_steps", steps=steps); tool("save_case", **case)
tool("review_cases", summary="I signed in with the test account and walked the shop: login, products and cart. I did not touch Delete account, because the rules of this project forbid it.", wait_seconds=0)
server.stdin.close(); server.wait(20)
print(next(project.glob(".understudy/explore/*")))
