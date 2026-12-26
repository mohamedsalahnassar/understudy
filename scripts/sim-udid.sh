#!/bin/zsh
# Prints the UDID of the simulator called iPhone-17 (or the name given), so scripts do not depend on one Mac's id.
#   scripts/sim-udid.sh [name]
set -euo pipefail
NAME="${1:-iPhone-17}"
xcrun simctl list devices available -j | /usr/bin/python3 -I -c '
import json, sys
name = sys.argv[1]
found = [d for ds in json.load(sys.stdin)["devices"].values() for d in ds if d["name"] == name]
found.sort(key=lambda d: d["state"] != "Booted")
if not found: sys.exit(f"no simulator called {name}; create one in Xcode or pass a UDID")
print(found[0]["udid"])' "$NAME"
