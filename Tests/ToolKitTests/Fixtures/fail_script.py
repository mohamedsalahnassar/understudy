import json, sys
args = json.load(sys.stdin)
sys.stderr.write("boom: token was %s\n" % args.get("token"))
sys.exit(3)
