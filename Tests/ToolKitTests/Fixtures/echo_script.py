import json, sys
args = json.load(sys.stdin)
print(json.dumps({"echo": args, "balance": 42}))
