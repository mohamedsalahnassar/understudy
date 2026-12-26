#!/bin/zsh
# Runs these playbooks on the booted simulator and checks the outcome of every step that met a pop-up.
#   CLI=<path>   command to use (default .build/release/understudy)
# Every run takes the device lock for itself and starts with the app's permissions reset, so the prompts appear. Prompts it leaves open are
# closed before the lock is released: they would be in the way of whoever runs next.
set -uo pipefail
cd "$(dirname "$0")/../.."
brand() { plutil -extract "$1" raw -o - config/brand.json; }
CLI="${CLI:-$PWD/.build/release/$(brand cliName)}"
HERE=playbooks/wdio-interrupts; OUT="$(mktemp -d)"; BAD=0
# expect <name> <exit code> <playbook> <closed: "title part>button,…"> <failures: "step text part>deviation,…">
expect() {
  local name=$1 code=$2 playbook=$3; shift 3
  scripts/device-lock.sh zsh -c '
    UDID=$(xcrun simctl list devices booted | grep -oE "[0-9A-F-]{36}" | head -1)
    xcrun simctl privacy "$UDID" reset all org.wdiodemoapp
    "$1" run "$2" --policy offline --no-memory --no-record --project "$3"; code=$?
    "$1" run "$4" --policy offline --no-memory --no-record --project "$3-cleanup" > "$3-cleanup.log" 2>&1 || echo "CLEANUP FAILED, see $3-cleanup.log"
    exit $code' run "$CLI" "$HERE/$playbook" "$OUT/$name" "$HERE/cleanup.feature.md" > "$OUT/$name.log" 2>&1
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
expect handled 0 handled.feature.md "your camera>Allow,your microphone>Don’t Allow,This button is>Ask me later" ""
expect unknown-prompt 1 unknown-prompt.feature.md "" ">unexpectedScreen"
expect no-healing 1 no-healing.feature.md "your camera>Don’t Allow" "Welcome back>assertionFailed,camera is ready>assertionFailed"
echo "run folders and logs: $OUT"
exit $BAD
