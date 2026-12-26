#!/bin/zsh
# Runs one playbook N times and writes build/flake-<name>.md: flake rate, wall time, step p50/p95, model calls.
# Every run takes the device lock for itself, so other work gets its turn between two runs. Exits 1 if any run did not pass.
# Memory and run folders live in <work dir>/flake/<name>/, apart from everybody else's. It starts empty, so run 1 resolves
# every step and the other runs replay.
#   scripts/flake.sh <playbook> <N>
#   POLICY=offline      model policy
#   CLI=<path>          command to use (default .build/release/understudy)
#   NOTES=<file>        Markdown to append to the report (default: the "## Notes" section of the report being replaced)
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# == 2 && -f $1 && $2 == <1-> ]] || { echo "usage: scripts/flake.sh <playbook> <N>" >&2; exit 2; }
brand() { plutil -extract "$1" raw -o - config/brand.json; }
export CLI_NAME="$(brand cliName)" WORK="$(brand workDirName)" POLICY="${POLICY:-offline}" NOTES="${NOTES:-}"
export CLI="${CLI:-$PWD/.build/release/$CLI_NAME}"
[[ -x "$CLI" ]] || { echo "no command at $CLI; run swift build -c release" >&2; exit 2; }
exec python3 -I -u - "$1" "$2" <<'PY'
import datetime, hashlib, json, os, pathlib, re, shutil, subprocess, sys, tempfile
playbook, n = sys.argv[1], int(sys.argv[2])
env = os.environ
cli = env["CLI"]
name = pathlib.Path(playbook).name.removesuffix(".feature.md")
home = pathlib.Path(env["WORK"], "flake", name).resolve()
memory = home / env["WORK"] / "memory"
shutil.rmtree(memory, ignore_errors=True)
home.mkdir(parents=True, exist_ok=True)
report = pathlib.Path(f"build/flake-{name}.md")
report.parent.mkdir(exist_ok=True)
sh = lambda *a: subprocess.run(a, capture_output=True, text=True).stdout.strip()

# Timed inside the lock, so waiting for another run is not counted.
TIMED = """import json,subprocess,sys,time
t=time.monotonic(); p=subprocess.run(sys.argv[2:],stdin=subprocess.DEVNULL,capture_output=True,text=True)
json.dump({"wall":time.monotonic()-t,"code":p.returncode,"out":p.stdout+p.stderr},open(sys.argv[1],"w"))"""

def pct(xs, q):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, max(0, -(-len(xs) * q // 100) - 1))] if xs else None  # nearest rank
ms = lambda v: "–" if v is None else f"{v:.0f}"

runs, started = [], datetime.datetime.now()
for i in range(1, n + 1):
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "r.json")
        subprocess.run(["scripts/device-lock.sh", sys.executable, "-I", "-c", TIMED, out, cli, "run", playbook,
                        "--policy", env["POLICY"], "--project", str(home)], stdin=subprocess.DEVNULL, check=True)
        r = json.load(open(out))
    m = re.search(r"^report: (.*)/report\.html$", r["out"], re.M)
    r["result"] = json.load(open(m[1] + "/result.json")) if m else None
    r["id"] = os.path.basename(m[1]) if m else "no run folder"
    r["load"] = os.getloadavg()[0]
    res = r["result"]
    r["status"] = res["status"] if res else "error"
    r["steps"] = [s for sc in (res["scenarios"] if res else []) for s in sc["steps"]]
    r["calls"], r["hits"] = (res["modelCalls"], res["memoryHits"]) if res else (0, 0)
    launches = [o["injectMs"] for s in r["steps"] for o in s["outcomes"] if o["channel"] == "launch"]
    r["launch"] = launches[0] if launches else None
    bad = [s for s in r["steps"] if s["status"] not in ("passed", "skipped")]
    r["why"] = "; ".join(f"step {s['index']} `{s['text']}`: {s['deviation']}: {s.get('message')}" for s in bad) or \
               ("" if r["code"] == 0 else " ".join(r["out"].split())[-300:])
    runs.append(r)
    print(f"{i}/{n} {r['status']} exit {r['code']} {r['wall']:.1f} s, launch {ms(r['launch'])} ms, {r['calls']} model calls, {r['hits']} hits, {r['id']} {r['why']}")

def split(s):
    """Where a step's time went. Evidence is captured after the step's own clock stops."""
    act = [o for o in s["outcomes"] if o["channel"] != "launch"]
    inject, settle = sum(o["injectMs"] for o in act), s.get("settleMs") or 0
    quiet = min(settle, 250 * len(act))
    return {"total": s["durationMs"], "inject": inject, "quiet": quiet, "app": settle - quiet, "rest": max(0, s["durationMs"] - inject - settle)}

def table(title, group):
    steps = [s for r in group for s in r["steps"] if s["status"] == "passed"]
    kinds = [("actions", [split(s) for s in steps if any(o["channel"] != "launch" for o in s["outcomes"])]),
             ("checks", [split(s) for s in steps if not s["outcomes"]])]
    out = [f"### {title}", "", "| Steps | n | total p50 / p95 | driver input | quiet window | app still moving | everything else |", "|---|---|---|---|---|---|---|"]
    for kind, xs in kinds:
        if not xs: continue
        cell = lambda k: f"{ms(pct([x[k] for x in xs], 50))} / {ms(pct([x[k] for x in xs], 95))}"
        out.append(f"| {kind} | {len(xs)} | **{cell('total')}** | " + " | ".join(cell(k) for k in ("inject", "quiet", "app", "rest")) + " |")
    return out + [""]

failed = [r for r in runs if r["code"] != 0 or r["status"] != "passed"]
passed = [r for r in runs if r not in failed]
between = []
for r in passed:
    for sc in r["result"]["scenarios"]:
        launch = sum(o["injectMs"] for s in sc["steps"] for o in s["outcomes"] if o["channel"] == "launch")
        between.append((sc["durationMs"] - launch - sum(s["durationMs"] for s in sc["steps"])) / len(sc["steps"]))
pair = lambda xs, f="{:.1f}": "–" if not xs else f"{f.format(pct(xs, 50))} / {f.format(pct(xs, 95))}"
notes = open(env["NOTES"]).read().strip() if env["NOTES"] else ""
if not notes and report.exists() and "\n## Notes\n" in (old := report.read_text()): notes = old.split("\n## Notes\n", 1)[1].strip()
binary = hashlib.sha256(open(cli, "rb").read()).hexdigest()[:12]
L = [f"# Flake check: {name}", "", f"Written by `scripts/flake.sh {playbook} {n}`.", "",
     f"- When: {started:%Y-%m-%d %H:%M} to {datetime.datetime.now():%H:%M}, on commit {sh('git', 'rev-parse', '--short', 'HEAD')}, binary sha256 `{binary}`",
     f"- Machine: {sh('sysctl', '-n', 'machdep.cpu.brand_string')}, macOS {sh('sw_vers', '-productVersion')}; load average per run {pair([r['load'] for r in runs])} (p50 / p95)",
     f"- Policy: `{env['POLICY']}`", "",
     f"**{len(failed)} of {n} runs did not pass: flake rate {100 * len(failed) / n:.0f} %.**", "",
     "| | p50 / p95 |", "|---|---|",
     f"| Wall time of a run, s (passed runs, without waiting for the device lock) | {pair([r['wall'] for r in passed])} |",
     f"| App launch, ms | {pair([r['launch'] for r in runs if r['launch']], '{:.0f}')} |",
     f"| Evidence and bookkeeping after each step, ms (not part of the step times) | {pair(between, '{:.0f}')} |",
     f"| Model calls | {sum(r['calls'] for r in runs)} in all runs, {sum(r['calls'] for r in runs[1:])} in runs 2 to {n} |", "",
     "## Step times, ms (p50 / p95)", ""]
L += table("Run 1: nothing in memory", runs[:1]) + (table(f"Runs 2 to {n}: replay", runs[1:]) if n > 1 else [])
L += ["\"Driver input\" is the call that taps, types or scrolls. The \"quiet window\" is the 250 ms the screen must hold still before the next",
      "step, so it is harness time. \"App still moving\" is the rest of the settle time: animations and waiting for the app. \"Everything",
      "else\" is reading the screen and choosing the element, and for checks also waiting until the text appears.", "",
      "## Runs that did not pass", ""]
L += [f"- Run {runs.index(r) + 1}, `{r['id']}`, exit {r['code']}: {r['why']}" for r in failed] or ["None."]
L += ["", f"Run folders: `{home.relative_to(pathlib.Path.cwd())}/{env['WORK']}/runs/`.", "", "## Every run", "",
      "| # | Run | Status | Wall s | Launch ms | Step p50 / p95 ms | Model calls | Memory hits |", "|---|---|---|---|---|---|---|---|"]
for i, r in enumerate(runs, 1):
    d = [s["durationMs"] for s in r["steps"] if s["status"] == "passed"]
    L.append(f"| {i} | `{r['id']}` | {r['status']} | {r['wall']:.1f} | {ms(r['launch'])} | {ms(pct(d, 50))} / {ms(pct(d, 95))} | {r['calls']} | {r['hits']} |")
if notes: L += ["", "## Notes", "", notes]
report.write_text("\n".join(L) + "\n")
print(f"{len(failed)} of {n} runs did not pass; wrote {report}")
sys.exit(1 if failed else 0)
PY
