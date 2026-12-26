#!/bin/sh
# Starts the fixture shop API in the background (pid in .shop-api.pid, log in .shop-api.log). Idempotent.
set -eu
cd "$(dirname "$0")"
PORT=${SHOP_API_PORT:-8790}
if [ -f .shop-api.pid ] && kill -0 "$(cat .shop-api.pid)" 2>/dev/null; then echo "already running (pid $(cat .shop-api.pid))"; exit 0; fi
nohup python3 -I server.py --port "$PORT" >.shop-api.log 2>&1 &
echo $! > .shop-api.pid
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  if curl -fsS "http://127.0.0.1:$PORT/health" >/dev/null 2>&1; then echo "shop-api up on http://127.0.0.1:$PORT (pid $(cat .shop-api.pid))"; exit 0; fi
  sleep 0.25
done
echo "shop-api did not start; see $(pwd)/.shop-api.log" >&2; exit 1
