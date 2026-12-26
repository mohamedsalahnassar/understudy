#!/bin/zsh
# Android version of playbooks/wdio-interrupts/run.sh: runs these playbooks on the booted emulator and checks the outcome of every
# step that met a pop-up. Needs an emulator that is already booted (adb), the demo app installed, and the device lock.
#   CLI=<path>   command to use (default .build/release/understudy)
#   SERIAL=<serial>     default emulator-5554
# The playbooks reset the app's data (and with it its permissions) for every scenario, so the prompts appear. Prompts a run leaves
# open are closed by cleanup.feature.md before the lock is released.
set -uo pipefail
cd "$(dirname "$0")/../.."
brand() { plutil -extract "$1" raw -o - config/brand.json; }
CLI="${CLI:-$PWD/.build/release/$(brand cliName)}"
HERE=playbooks/wdio-android; OUT="$(mktemp -d)"; BAD=0; SERIAL="${SERIAL:-emulator-5554}"
# expect <name> <exit code> <playbook> <closed: "title part>button,…"> <failures: "step text part>deviation,…">
expect() {
  local name=$1 code=$2 playbook=$3; shift 3
  scripts/device-lock.sh zsh -c '
    "$1" run "$2" --platform android --device "$5" --policy offline --no-memory --no-record --project "$3"; code=$?
    "$1" run "$4" --platform android --device "$5" --policy offline --no-memory --no-record --project "$3-cleanup" > "$3-cleanup.log" 2>&1 || echo "CLEANUP FAILED, see $3-cleanup.log"
    exit $code' run "$CLI" "$HERE/$playbook" "$OUT/$name" "$HERE/cleanup.feature.md" "$SERIAL" > "$OUT/$name.log" 2>&1
  local got=$?
  python3 -I - "$OUT/$name" $got $code "$@" <<'PY' || BAD=1
import json, pathlib, sys
root, got, want = pathlib.Path(sys.argv[1]), int(sys.argv[2]), int(sys.argv[3])
pairs = lambda a: [tuple(x.split(">")) for x in a.split(",") if x]
found = sorted(root.glob("*/runs/*/result.json"))
steps = [s for sc in json.loads(found[-1].read_text())["scenarios"] for s in sc["steps"]] if found else []
print(f"== {root.name}: exit {got} (expected {want})")
for s in steps:
    if s.get("interruptions") or s["status"] in ("failed", "error"):
        print(f"   {s['index']:2d} {s['status']:7s}{s['deviation']:17s}{s['text']}\n      {s.get('message')}")
closed = [(i["title"], i["button"]) for s in steps for i in s.get("interruptions") or []]
broken = [(s["text"], s["deviation"]) for s in steps if s["status"] in ("failed", "error")]
same = lambda have, expected: len(have) == len(expected) and all(b[0] in a[0] and a[1] == b[1] for a, b in zip(have, expected))
log = root.with_suffix(".log").read_text()
ok = got == want and same(closed, pairs(sys.argv[4])) and same(broken, pairs(sys.argv[5])) and "CLEANUP FAILED" not in log
print("   ok" if ok else f"   NOT AS EXPECTED: closed {closed}, failed {broken}")
sys.exit(not ok)
PY
  (( got == code )) || tail -20 "$OUT/$name.log"
}
expect handled 0 handled.feature.md "take pictures>While using the app,record audio>Don’t allow,This button is>ASK ME LATER" ""
expect unknown-prompt 1 unknown-prompt.feature.md "" ">unexpectedScreen"
echo "run folders and logs: $OUT"
exit $BAD
