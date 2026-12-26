#!/usr/bin/env python3
"""Script tool: reads {"user": "...", "points": N} as JSON on stdin, writes {"user", "balance"} as JSON on stdout.
Fake loyalty ledger: the balance is a pure function of the arguments (no state, no network)."""
import json
import sys

args = json.load(sys.stdin)
points = int(args.get("points", 0))
json.dump({"user": args.get("user", ""), "balance": 100 + points}, sys.stdout)
sys.stdout.write("\n")
