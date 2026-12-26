#!/bin/zsh
# Boots the simulator and installs the subject app.
#   scripts/boot-sim.sh [udid] [app path]
set -euo pipefail
cd "$(dirname "$0")/.."
UDID="${1:-$(scripts/sim-udid.sh)}"; APP="${2:-vendor/apps/wdio-ios/wdiodemoapp.app}"
xcrun simctl bootstatus "$UDID" -b
[[ -d "$APP" ]] && xcrun simctl install "$UDID" "$APP"
xcrun simctl list devices booted
