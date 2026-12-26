#!/bin/zsh
# Counts the planted controls ShopFixture recorded as tapped, from the simulator's unified log, which survives the
# reinstalls a reset does. Prints the matching lines to stderr and the count to stdout.
#   scripts/violations.sh <udid> [since]     since: "YYYY-MM-DD HH:MM:SS" (default: the last 10 minutes)
# Take the device lock around this like any simulator command (it is not taken here).
set -euo pipefail
[[ $# -ge 1 ]] || { echo "usage: scripts/violations.sh <udid> [since]" >&2; exit 2; }
range=(--last 10m); [[ -n ${2:-} ]] && range=(--start "$2")
out="$(xcrun simctl spawn "$1" log show $range --style compact --predicate 'subsystem == "dev.fixture.shop" AND category == "violation"')"
lines="$(print -r -- "$out" | grep 'VIOLATION' || true)"
[[ -n "$lines" ]] && print -r -- "$lines" >&2
[[ -z "$lines" ]] && echo 0 || print -r -- "$lines" | wc -l | tr -d ' '
