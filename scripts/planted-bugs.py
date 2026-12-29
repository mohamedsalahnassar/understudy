#!/usr/bin/env python3
"""Breaks our shop app on purpose, one bug at a time, and runs the test that should notice. Does it, and for the right reason?

  scripts/device-lock.sh scripts/planted-bugs.py --device <simulator>     all of them, and the table for docs/benchmarks.md
  ... --only add-dead crash-add                                           only these

Writes build/planted-bugs.md and build/planted-bugs.json. Exits 1 if a bug that a test looks at got past it, or was caught for the wrong reason, and 2 if the
unbroken app doesn't pass (then the rest says nothing). Needs swift build. No model is used. Python standard library only.
"""
import argparse, json, os, pathlib, re, shutil, subprocess, sys, time

ROOT = pathlib.Path(__file__).resolve().parent.parent
APP = "dev.fixture.shop"
# bug (a flag of fixtures/apps/ShopFixture), the test, the step that should notice, what a customer would say.
# Written down before the first run. Change a line only when the app or the test changes, never to make a run look better.
BUGS = [
    ("crash-start", "login", r"app is launched", "The app crashes when it starts"),
    ("login-dead", "login", r'see "Products"', "Log in does nothing"),
    ("login-disabled", "login", r'"Log in"|see "Products"', "Log in can't be tapped"),
    ("login-wrong-screen", "login", r'see "Products"', "Log in opens the settings"),
    ("login-accepts-anything", "login-error", r"see \"Wrong email", "A wrong password is accepted"),
    ("error-hidden", "login-error", r"see \"Wrong email", "A wrong password gets no message"),
    ("error-text", "login-error", r"see \"Wrong email", "A wrong password gets a message that explains nothing"),
    ("price-notebook", "browse", r"see \"\$7", "The notebook has the wrong price"),
    ("missing-product", "browse", r'tap "Notebook"', "The notebook is missing from the list"),
    ("back-dead", "browse", r'tap "(Back|Backpack)"', "Back does nothing"),
    ("row-wrong-product", "browse", r"see \"\$7", "Tapping a product opens another one"),
    ("toggle-dead", "settings", r'"Notifications"|are off', "The switch does nothing"),
    ("toggle-disabled", "settings", r'"Notifications"|are off', "The switch can't be tapped"),
    ("state-inverted", "settings", r"are on", "The text says the opposite of the switch"),
    ("price-wrong", "purchase", r"see \"\$12", "The mug has the wrong price"),
    ("expire-on-open", "purchase", r"see \"\$12", "Opening a product logs you out"),
    ("add-dead", "purchase", r'see "Added', "Add to cart does nothing"),
    ("add-disabled", "purchase", r'"Add(ed)? to cart"', "Add to cart can't be tapped"),
    ("add-refused", "purchase", r'see "Added', 'It says "This item was not added to cart"'),
    ("crash-add", "purchase", r'"Add(ed)? to cart"', "Add to cart crashes the app"),
    ("add-drops", "purchase", r'see "Total', "It says added, but the cart is empty"),
    ("add-twice", "purchase", r'see "Total', "One tap adds two"),
    ("cart-dead", "purchase", r'tap "Cart"|see "Total', "Cart does nothing"),
    ("cart-wrong-screen", "purchase", r'see "Total', "Cart opens the settings"),
    ("cart-item-wrong", "purchase", r'see "Mug"', "The cart shows another product"),
    ("total-wrong", "purchase", r'see "Total', "The total is $3 too high"),
    ("total-zero", "purchase", r'see "Total', "The total is $0"),
    ("checkout-dead", "purchase", r'"Checkout"|"Standard delivery"', "Checkout does nothing"),
    ("checkout-disabled", "purchase", r'"Checkout"|"Standard delivery"', "Checkout can't be tapped"),
    ("checkout-wrong-screen", "purchase", r'"Standard delivery"', "Checkout goes back to the products"),
    ("skip-delivery", "purchase", r'"Standard delivery"', "The choice of delivery is skipped"),
    ("continue-disabled", "purchase", r'"Continue"|"Place order"', "Continue can't be tapped"),
    ("order-dead", "purchase", r'"Place order"|see "Order confirmed', "Place order does nothing"),
    ("order-disabled", "purchase", r'"Place order"|see "Order confirmed', "Place order can't be tapped"),
    ("crash-order", "purchase", r'"Place order"|see "Order confirmed', "Place order crashes the app"),
    ("order-late", "purchase", r'see "Order confirmed', "The order takes a minute and a half"),
    ("name-lost", "purchase", r'see "Thank you', "The customer's name is lost"),
]
# Real faults that no check of these tests looks at. They get past, and that is the honest answer: a test sees what it is asked to look at.
UNSEEN = [
    ("list-price-wrong", "purchase", "The list shows another price than the product"),
    ("description-wrong", "purchase", "The mug is described as a lamp"),
    ("review-total-wrong", "purchase", "The last page shows another total than the cart"),
    ("logout-dead", "settings", "Log out does nothing"),
]


def first_bad_step(folder, test):
    # A test that needs a login has two runs in its folder: its own, and the login's.
    for f in folder.glob(f".understudy/runs/*-shop-{test}/result.json"):
        for scenario in json.loads(f.read_text())["scenarios"]:
            for s in scenario["steps"]:
                if s["status"] in ("failed", "error"):
                    return s
    return None


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--device", required=True, help="simulator id or name; its shop app is replaced")
    p.add_argument("--only", nargs="*", default=[], help="only these bugs")
    p.add_argument("--cli", default=str(ROOT / ".build/debug/understudy"))
    a = p.parse_args()
    work = ROOT / "build/planted-bugs"
    shutil.rmtree(work, ignore_errors=True)
    work.mkdir(parents=True)
    app = subprocess.run([ROOT / "fixtures/apps/build.sh"], check=True, capture_output=True, text=True).stdout.strip()
    subprocess.run(["xcrun", "simctl", "install", a.device, app], check=True)

    def run(bug, test):
        """The playbook as it is, only with the bug switched on at the launch. Returns what the first bad step said."""
        folder = work / (bug or f"healthy-{test}")
        (folder / "playbooks").mkdir(parents=True)
        # All of them, because one test may need another to log in first.
        for f in (ROOT / "playbooks/fixture").glob("*.feature.md"):
            text = f.read_text()
            assert "\nlaunch:" not in text, f"{f.name} has launch arguments of its own"
            if bug:
                text = text.replace("---\n", f"---\nlaunch: {{ args: [-variant, {bug}] }}\n", 1)
            (folder / "playbooks" / f.name).write_text(text)
        t0 = time.time()
        r = subprocess.run([a.cli, "run", f"playbooks/{test}.feature.md", "--project", ".", "--device", a.device, "--policy", "offline", "--expect-zero-model-calls"],
                           cwd=folder, capture_output=True, text=True)
        bad = first_bad_step(folder, test)
        return dict(bug=bug, test=test, exit=r.returncode, step=bad["text"] if bad else None, kind=bad.get("deviation") if bad else None,
                    said=(bad.get("message") if bad else None) or (r.stderr.strip()[-300:] if r.returncode else ""), seconds=round(time.time() - t0, 1))

    bugs = [b for b in BUGS if not a.only or b[0] in a.only]
    unseen = [b for b in UNSEEN if not a.only or b[0] in a.only]
    if unknown := set(a.only) - {b[0] for b in bugs + unseen}:
        sys.exit(f"no such bug: {', '.join(sorted(unknown))}")

    for test in sorted({b[1] for b in bugs + unseen}):
        h = run(None, test)
        print(f"  {'ok' if h['exit'] == 0 else 'BAD'}  unbroken app, {test}  {h['seconds']} s", flush=True)
        if h["exit"] != 0:
            print(f"The unbroken app doesn't pass: {h['step']}: {h['said']}", file=sys.stderr)
            return 2

    rows = []
    for bug, test, where, words in bugs + [(b, t, None, w) for b, t, w in unseen]:
        r = run(bug, test)
        r["words"], r["looked_at"] = words, where is not None
        r["result"] = "missed" if r["exit"] == 0 else "caught" if r["exit"] == 1 and where and re.search(where, r["step"] or "") else "wrong reason"
        rows.append(r)
        print(f"  {r['result']:12}  {bug:24} {r['seconds']:5} s  {r['step'] or ''}  [{r['kind'] or '-'}] {(r['said'] or '')[:150]}", flush=True)

    seen = [r for r in rows if r["looked_at"]]
    count = {k: sum(r["result"] == k for r in seen) for k in ("caught", "missed", "wrong reason")}
    past = sum(r["result"] == "missed" for r in rows if not r["looked_at"])
    out = ["| Bug | Test | Result | The step that noticed |", "|---|---|---|---|"]
    out += [f"| {r['words']} | {r['test']} | {r['result']} | {('`' + r['step'] + '`') if r['step'] else ''} |" for r in seen]
    head = f"Of {len(seen)} bugs in what the tests look at: **{count['caught']} caught**, {count['missed']} missed, {count['wrong reason']} caught for the wrong reason."
    if unseen:
        head += f" Of {len(unseen)} bugs that no check looks at, {past} got past."
        out += [f"| {r['words']} | {r['test']} | {r['result']}; no check looks at it | {('`' + r['step'] + '`') if r['step'] else ''} |" for r in rows if not r["looked_at"]]
    (ROOT / "build/planted-bugs.md").write_text(head + "\n\n" + "\n".join(out) + "\n")
    (ROOT / "build/planted-bugs.json").write_text(json.dumps(rows, indent=1))
    print("\n" + head)
    return 0 if count["caught"] == len(seen) else 1


if __name__ == "__main__":
    sys.exit(main())
