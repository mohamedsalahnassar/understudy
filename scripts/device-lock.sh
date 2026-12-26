#!/bin/sh
# Run a command while holding the shared device lock, so only one agent drives a simulator or emulator at a time.
# Usage: scripts/device-lock.sh <command> [args...]   (waits for the lock; releases it when the command exits)
LOCK="${TMPDIR:-/tmp}/understudy-device.lock"
exec python3 -I -c 'import fcntl,os,sys,subprocess
f=open(sys.argv[1],"w"); fcntl.flock(f,fcntl.LOCK_EX)
sys.exit(subprocess.call(sys.argv[2:]))' "$LOCK" "$@"
