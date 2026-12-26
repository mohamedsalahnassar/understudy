import json, sys, time
args = json.load(sys.stdin)
sys.stderr.write("waiting with %s\n" % args.get("token"))
sys.stderr.flush()
time.sleep(30)
