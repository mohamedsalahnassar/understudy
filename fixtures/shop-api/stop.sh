#!/bin/sh
# Stops the API started by start.sh.
cd "$(dirname "$0")"
if [ -f .shop-api.pid ]; then kill "$(cat .shop-api.pid)" 2>/dev/null || true; rm -f .shop-api.pid; echo stopped; else echo "not running"; fi
