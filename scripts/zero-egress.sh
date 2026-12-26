#!/bin/zsh
# Zero-egress proof that does not trust the engine's own log.
#
# Runs playbooks with the app bundle's engine inside a network-denied sandbox (sandbox-exec with
# scripts/zero-egress/profile.sb: loopback and local Unix sockets only, no DNS). The engine is started with TCC
# responsibility disclaimed, so the bundle's own Screen Recording and Accessibility grants apply; the simulator,
# Device Hub and the app under test run outside the sandbox. For each run it then:
#   - checks with sandbox_check(2) that the engine pid and every child seen were sandboxed,
#   - samples `lsof -i` for that process tree once a second and keeps any non-loopback socket,
#   - asks the kernel's sandbox log what it denied to that process tree during the run,
#   - plants one outbound connection (curl to 1.1.1.1) in the same sandbox as a negative control and checks the kernel
#     denied and logged it,
#   - writes sandbox.json and runs `<cli> attest <run dir>` (egress-attestation.json); both go to <run dir>/rerendered/
#     when the run has a manifest, so the manifest keeps verifying.
#
# It does not take the device lock: run it under scripts/device-lock.sh. It never calls ci-local.sh or score.py.
#   scripts/device-lock.sh scripts/zero-egress.sh [--policy offline|local] [--device ID] [--project DIR] [--no-memory] playbook…
# An org policy, if any, comes from the usual places; <CLI>_ORG_POLICY and <CLI>_ORG_POLICY_KEYS are passed through.
# Exit: 0 every run passed with no denied or non-loopback egress and the negative control was denied; 1 otherwise.
set -uo pipefail
ROOT="${0:A:h:h}"
brand() { plutil -extract "$1" raw -o - "$ROOT/config/brand.json"; }
CLI_NAME="$(brand cliName)"; CLI="${CLI:-$ROOT/.build/release/$CLI_NAME}"
PROFILE="$ROOT/scripts/zero-egress/profile.sb"
WORKDIR_NAME="$(brand workDirName)"

POLICY=offline; DEVICE=""; PROJECT="$PWD"; EXTRA=(); PLAYBOOKS=()
while (( $# )); do
  case "$1" in
    --policy) POLICY="$2"; shift 2;;
    --device) DEVICE="$2"; shift 2;;
    --project) PROJECT="${2:A}"; shift 2;;
    --no-memory|--no-record|--expect-zero-model-calls) EXTRA+=("$1"); shift;;
    -*) print -u2 "zero-egress: unknown option $1"; exit 64;;
    *) PLAYBOOKS+=("${1:A}"); shift;;
  esac
done
(( ${#PLAYBOOKS} )) || { print -u2 "usage: zero-egress.sh [--policy offline|local] [--device ID] [--project DIR] playbook…"; exit 64; }
[[ -x "$CLI" ]] || { print -u2 "zero-egress: no command at $CLI (swift build -c release)"; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/zero-egress.XXXXXX")"; trap 'rm -rf "$WORK"' EXIT
clang -O2 -o "$WORK/helper" "$ROOT/scripts/zero-egress/helper.c" 2>"$WORK/clang.log" || { cat "$WORK/clang.log"; exit 2; }
PROFILE_SHA="$(shasum -a 256 "$PROFILE" | cut -d' ' -f1)"

# A sidecar left running would sit outside the sandbox and be reused: stop it first (local policy).
if [[ $POLICY != offline ]]; then
  for p in $(pgrep -f 'sidecar/server.py' 2>/dev/null); do print "stopping a model sidecar that was already running (pid $p)"; kill $p 2>/dev/null; done
  sleep 1
fi

tree_of() {   # pid and all descendants
  local -a out=($1) queue=($1); local p c
  while (( ${#queue} )); do p=$queue[1]; queue=(${queue[2,-1]}); for c in $(pgrep -P $p 2>/dev/null); do out+=($c); queue+=($c); done; done
  print -r -- ${out[@]}
}

negative_control() {   # one planted outbound attempt in the same sandbox; prints "denied <pid>" or "NOT denied <pid>"
  local t0="$(date '+%Y-%m-%d %H:%M:%S')" pid
  "$WORK/helper" spawn /usr/bin/sandbox-exec -f "$PROFILE" /usr/bin/curl -sS -m 5 -o /dev/null https://1.1.1.1/ 2>"$WORK/nc.err" >/dev/null
  pid="$(sed -n 's/^spawned //p' "$WORK/nc.err" | head -1)"
  sleep 2
  if /usr/bin/log show --start "$t0" --style compact --predicate 'sender == "Sandbox"' 2>/dev/null | grep -q "curl($pid) deny(1) network-outbound"; then
    print "denied $pid"; else print "NOT denied $pid"; fi
}

overall=0
for pb in "${PLAYBOOKS[@]}"; do
  print "== $pb (policy $POLICY, sandboxed)"
  ev="$WORK/events.jsonl"; : > "$ev"; : > "$WORK/spawn.err"
  t0="$(date '+%Y-%m-%d %H:%M:%S')"
  args=(run "$pb" --policy "$POLICY" --project "$PROJECT" --json "${EXTRA[@]}")
  [[ -n "$DEVICE" ]] && args+=(--device "$DEVICE")
  "$WORK/helper" spawn /usr/bin/sandbox-exec -f "$PROFILE" "$CLI" "${args[@]}" >"$ev" 2>"$WORK/spawn.err" &
  launcher=$!
  unset seen sandboxed; typeset -A seen sandboxed; nonloop=(); samples=0; engine=""; : > "$WORK/lsof.txt"
  while kill -0 $launcher 2>/dev/null; do
    [[ -z "$engine" ]] && engine="$(sed -n 's/^spawned //p' "$WORK/spawn.err" | head -1)"
    if [[ -n "$engine" ]] && kill -0 "$engine" 2>/dev/null; then
      for p in $(tree_of $engine); do
        if [[ -z "${seen[$p]:-}" ]]; then
          seen[$p]="$(ps -o comm= -p $p 2>/dev/null | xargs basename 2>/dev/null)"
          sandboxed[$p]="$("$WORK/helper" check $p | sed -n 's/.*sandboxed=//p')"
        fi
      done
      pids="${(j:,:)${(k)seen}}"
      lsof -a -i -n -P -p "$pids" 2>/dev/null | grep -v '^COMMAND' >> "$WORK/lsof.txt"
      (( samples++ ))
    fi
    sleep 1
  done
  wait $launcher; code=$?
  # Sockets whose every endpoint is not loopback count (a listener on *:port counts too).
  while IFS= read -r line; do nonloop+=("$line"); done < <(python3 -I -c 'import re,sys
loop = lambda h: h.startswith("127.") or h in ("[::1]", "localhost")
seen = set()
for l in open(sys.argv[1]):
    m = re.search(r"(TCP|UDP) (\S+)", l)
    if not m: continue
    ends = [e.rsplit(":", 1)[0] for e in m.group(2).split("->")]
    if not all(loop(h) for h in ends):
        key = " ".join(l.split()[:2] + [m.group(0)])
        if key not in seen: seen.add(key); print(l.strip())' "$WORK/lsof.txt")
  t1="$(date '+%Y-%m-%d %H:%M:%S')"
  rundir="$(python3 -I -c 'import json,sys
d=""
for l in open(sys.argv[1]):
    try: e=json.loads(l)
    except Exception: continue
    if "runFinished" in e: d=e["runFinished"]["runDir"]
print(d)' "$ev" 2>/dev/null)"
  chain=()
  if [[ -n "$engine" ]]; then
    chain+=("engine pid $engine was started by sandbox-exec, which becomes the engine (same pid)")
    for p in ${(k)seen}; do chain+=("$p ${seen[$p]} sandboxed=${sandboxed[$p]}"); done
  fi
  # What the kernel denied to this process tree during the run.
  denies=()
  if (( ${#seen} )); then
    pat="(${(j:|:)${(k)seen}})"
    while IFS= read -r line; do denies+=("$line"); done < <(/usr/bin/log show --start "$t0" --end "$t1" --style compact --predicate 'sender == "Sandbox"' 2>/dev/null \
      | grep -E "\($pat\) deny\([0-9]+\) network" | sed -E 's/^.*Sandbox: //')
  fi
  nc="$(negative_control)"
  all_sandboxed=true; for p in ${(k)sandboxed}; do [[ "${sandboxed[$p]}" == 1 ]] || all_sandboxed=false; done
  [[ -n "$engine" ]] || all_sandboxed=false
  print "exit $code; run folder: ${rundir:-none}"
  print "engine pid ${engine:-?}; processes seen: ${#seen}; all sandboxed: $all_sandboxed"
  print "kernel network denies for the engine's tree: ${#denies}; lsof samples: $samples, non-loopback sockets: ${#nonloop}"
  print "negative control (curl to 1.1.1.1 in the same sandbox): $nc"
  for d in "${denies[@]}"; do print "  deny: $d"; done
  for n in "${nonloop[@]}"; do print "  socket: $n"; done
  if [[ -n "$rundir" && -d "$rundir" ]]; then
    evdir="$rundir"; [[ -f "$rundir/manifest.json" || -f "$rundir/manifest.signed.json" ]] && { evdir="$rundir/rerendered"; mkdir -p "$evdir"; }   # keep a sealed run verifying
    python3 -I - "$evdir/sandbox.json" "$PROFILE" "$PROFILE_SHA" "$code" "$all_sandboxed" "$samples" "$nc" "$POLICY" \
      "${(pj:\x1f:)chain}" "${(pj:\x1f:)denies}" "${(pj:\x1f:)nonloop}" <<'PY'
import json, sys
out, profile, sha, code, allsb, samples, nc, policy, chain, denies, nonloop = sys.argv[1:12]
split = lambda s: [x for x in s.split("\x1f") if x]
d = {"tool": "sandbox-exec", "profile": profile, "profileSHA256": sha, "exitCode": int(code),
     "command": f"helper spawn sandbox-exec -f profile.sb <engine> run … --policy {policy}",
     "engineInsideSandbox": allsb == "true", "processChain": split(chain), "deniedOutbound": len(split(denies)),
     "deniedSample": split(denies)[:20], "negativeControlDenied": nc.startswith("denied"), "lsofSamples": int(samples),
     "lsofNonLoopback": split(nonloop)[:20],
     "note": "Kernel sandbox: network denied except loopback and local Unix sockets (DNS resolver denied) for the engine and its children. "
             "The simulator, Device Hub and the app under test ran outside the sandbox."}
json.dump(d, open(out, "w"), indent=2, sort_keys=True)
PY
    "$CLI" attest "$rundir" | sed 's/^/  /'
  fi
  if (( code != 0 )) || [[ $all_sandboxed != true ]] || (( ${#denies} )) || (( ${#nonloop} )) || [[ $nc != denied* ]]; then overall=1; fi
done
exit $overall
