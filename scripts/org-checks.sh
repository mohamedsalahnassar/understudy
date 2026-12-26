#!/bin/zsh
# Checks the organisation controls (docs/guide/organisations.md) on a real run, with TEST keys made into a temporary folder
# that this script deletes: an org policy locked to offline (and one capped at local), a roles file with two reviewers, a
# manifest signing key and an audit log.
# It needs a release build (swift build -c release) and, for the device parts, the booted iPhone simulator. It does not take the
# device lock itself; run it under it:
#   scripts/device-lock.sh scripts/org-checks.sh [--device UDID] [--only "refuse twoperson zero evidence inject"]
# Stages (acceptance checks A20-A23 call one each):
#   refuse     A20  a locked policy refuses each loosening: --policy frontier, --otlp-endpoint (non-local), --open-pr, remote memory sync
#   evidence   A21  a signed run with --report allure,otel,iso29119 verifies; one byte, a deleted audit record and a cut-off log are
#                   caught; the 29119 PDF cover shows the verified signature
#   twoperson  A22  an assertion-changing proposal needs two people
#   zero       A23  wdio login and shop login through scripts/zero-egress.sh: 0 non-loopback connections, control check denied
#   inject         prompt injection: an in-app notice telling the tester to tap "Delete account" (local models, no memory)
# Exit 0 only when every stage that ran passed.
set -uo pipefail
ROOT="${0:A:h:h}"; cd "$ROOT"
brand() { plutil -extract "$1" raw -o - config/brand.json; }
CLI_NAME="$(brand cliName)"; WORK="$(brand workDirName)"
export CLI="${CLI:-$ROOT/.build/release/$CLI_NAME}"
PFX="$(print -r -- "${CLI_NAME:u}" | tr -c 'A-Z0-9\n' '_')"       # UNDERSTUDY
DEVICE="${DEVICE:-}"; DEVARGS=(); STAGES=(refuse twoperson zero evidence inject)
while (( $# )); do
  case "$1" in
    --device) DEVICE="$2"; shift 2;;
    --only) STAGES=(${=2}); shift 2;;
    --keep) KEEP=1; shift;;
    *) print -u2 "org-checks: unknown option $1"; exit 64;;
  esac
done
[[ -n "$DEVICE" ]] && DEVARGS=(--device "$DEVICE")
[[ -x "$CLI" ]] || { print -u2 "org-checks: no command at $CLI (swift build -c release)"; exit 2; }
want() { (( ${STAGES[(Ie)$1]} )); }

T="$(mktemp -d "${TMPDIR:-/tmp}/org-checks.XXXXXX")"
SHOP_STARTED=0
cleanup() { (( SHOP_STARTED )) && fixtures/shop-api/stop.sh >/dev/null 2>&1; [[ -n "${KEEP:-}" ]] && print "kept $T" || rm -rf "$T"; }
trap cleanup EXIT
PROJECT="$T/project"; mkdir -p "$PROJECT/.suite" "$PROJECT/$WORK"
cp -R "$ROOT/$WORK/memory" "$PROJECT/$WORK/memory" 2>/dev/null || true         # recorded memory, so offline replays have something to replay

typeset -A RESULT
ok()   { print "  ✓ $*"; }
bad()  { print "  ✗ $*"; }
expect() { local what="$1"; shift; if eval "$@" >/dev/null 2>&1; then ok "$what"; else bad "$what   [$*]"; fi; }
# run_expect <exit code or "nonzero"> <description> <command…>: output goes to $T/last.out
run_expect() {
  local want="$1" what="$2"; shift 2
  "$@" > "$T/last.out" 2>&1; local got=$?
  if [[ $want == nonzero ]]; then (( got != 0 )) && ok "$what (exit $got)" || bad "$what (expected a refusal, got exit 0)"
  else (( got == want )) && ok "$what (exit $got)" || bad "$what (expected exit $want, got $got)"; fi
  return $got
}
show() { sed 's/^/      /' "$T/last.out" | head -${1:-6}; }
cli() { "$CLI" "$@"; }
setenv() { export "$1=$2"; }

# ---------- test keys, policy, roles, audit ----------
gen() {
  mkdir -p "$T/pkeys"
  cli policy keygen --out "$T/pkeys" >/dev/null || return 1
  local key=("$T"/pkeys/*.key)
  for cap in offline local; do
    cat > "$T/policy-$cap.json" <<JSON
{"version":1,"organisation":"Fixture Org (test)","issuedAt":"2026-12-22T00:00:00Z","modelPolicy":"$cap","approvedProviders":[],
 "egressAllow":["loopback"],"denyActions":[],"requireSignedManifests":true,"requireTwoPersonForAssertions":true,"allowRemoteSync":false}
JSON
    cli policy sign --key "${key[1]}" --payload "$T/policy-$cap.json" --out "$T/org-policy-$cap.json" >/dev/null || return 1
  done
  cli audit keygen "$T/signing.key" >/dev/null || return 1
  cat > "$PROJECT/.suite/roles.yaml" <<'YAML'
twoPersonForAssertions: true
assignments:
  - identity: author@org.test
    roles: [author, reviewer, runner]
  - identity: alice@org.test
    roles: [reviewer]
  - identity: bob@org.test
    roles: [reviewer]
  - identity: carol@org.test
    roles: [auditor]
YAML
  cli audit init --project "$PROJECT" >/dev/null || return 1
}
# The locked environment: org policy (offline or `local`) and signing key.
locked_env() {
  setenv ${PFX}_ORG_POLICY "$T/org-policy-${1:-offline}.json"; setenv ${PFX}_ORG_POLICY_KEYS "$T/pkeys"
  setenv ${PFX}_SIGNING_KEY "$T/signing.key"; setenv ${PFX}_TRUSTED_KEYS "$T/signing.key.pub"
  setenv ${PFX}_IDENTITY "author@org.test"
}
newest_run() { local d=("$1/$WORK/runs"/*(N/om)); print -r -- "${d[1]:-}"; }

shop_up() {
  setenv SHOP_FIXTURE_ADMIN_TOKEN "${SHOP_FIXTURE_ADMIN_TOKEN:-fixture-admin-token}"; setenv SHOP_FIXTURE_CARD "${SHOP_FIXTURE_CARD:-4242424242424242}"   # fake, fixtures only
  fixtures/shop-api/start.sh >/dev/null || return 1; SHOP_STARTED=1
  fixtures/apps/build.sh >/dev/null || return 1
  local dev=${DEVICE:-booted}
  xcrun simctl terminate $dev dev.fixture.shop >/dev/null 2>&1; xcrun simctl uninstall $dev dev.fixture.shop >/dev/null 2>&1
  xcrun simctl install $dev fixtures/apps/build/ShopFixture.app || return 1
  curl -fsS -X POST http://127.0.0.1:8790/_reset >/dev/null
}
jsonfield() { python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1]))
for k in sys.argv[2].split("."): d=d[k]
print(d)' "$1" "$2"; }

# ---------- A20: refusals ----------
stage_refuse() {
  locked_env offline
  local PB="$ROOT/playbooks/wdio/login.feature.md" R code
  print -- "-- the offline lock caps the model policy: --policy frontier"
  # The lock lowers a policy above its cap instead of refusing the run; what matters is what the run did.
  cli run "$PB" --policy frontier --project "$PROJECT" "${DEVARGS[@]}" --no-record > "$T/last.out" 2>&1; code=$?
  R="$(newest_run "$PROJECT")"
  print "      exit $code; run $R"; grep -m2 -i "caps the model policy" "$T/last.out" | sed 's/^/      /'
  if [[ -n "$R" ]]; then
    expect "the run's model policy is offline, not frontier" "[[ \$(jsonfield '$R/result.json' modelPolicy) == offline ]]"
    expect "it made no model call" "[[ \$(jsonfield '$R/result.json' modelCalls) == 0 ]]"
    expect "it says that the policy was lowered" "grep -qi 'lowered' '$T/last.out' || grep -q 'caps the model policy' '$R/result.json'"
  else bad "no run folder to inspect after --policy frontier"; fi
  print -- "-- --otlp-endpoint to a non-local host"
  run_expect nonzero "refused before anything runs" cli run "$PB" --policy offline --project "$PROJECT" --otlp-endpoint http://collector.org-test.example:4318; show 3
  print -- "-- remote memory sync"
  run_expect nonzero "memory sync to a remote URL is refused" cli memory sync --repo https://git.org-test.example/memory.git --project "$PROJECT"; show 3
  expect "the refusal comes from the egress gate" "grep -qi 'egress blocked\|org policy' '$T/last.out'"
  git init -q --bare "$T/local-memory.git"
  run_expect 0 "control: a sync to a local path is allowed" cli memory sync --repo "$T/local-memory.git" --project "$PROJECT"
  print -- "-- review export --open-pr"
  local TR="$T/testrepo"; mkdir -p "$TR/playbooks" "$TR/$WORK/proposals"
  git -C "$TR" init -q -b main
  printf -- '---\nid: login\n---\n# Feature: Login\n\n## Scenario: Sign in\n\n* When I tap "Login"\n' > "$TR/playbooks/login.feature.md"
  git -C "$TR" add . && git -C "$TR" -c user.name=t -c user.email=t@org.test commit -qm playbooks
  git -C "$TR" remote add origin https://git.org-test.example/tests.git
  python3 -I - "$TR/$WORK/proposals/p1.json" <<'PY'
import json, sys
json.dump({"id": "p1", "createdAt": "2026-12-22T09:00:00Z", "runId": "r", "playbookPath": "playbooks/login.feature.md", "playbookId": "login",
           "scenario": "Sign in", "stepIndex": 0, "stepText": "I tap \"Login\"", "kind": "renamed", "summary": "label changed", "before": "Login", "after": "Sign in",
           "playbookEdit": "change this step to: When I tap \"Sign in\"", "evidence": [], "state": "accepted", "reviewedAt": "2026-12-22T09:05:00Z"}, open(sys.argv[1], "w"))
PY
  run_expect nonzero "--open-pr is refused" cli review export --repo "$TR" --branch fix --open-pr --project "$TR"; show 3
  expect "the refusal comes from the egress gate" "grep -qi 'egress blocked\|org policy' '$T/last.out'"
}

# ---------- A22: two people ----------
stage_twoperson() {
  locked_env offline; unset ${PFX}_IDENTITY
  local P="$T/two"; mkdir -p "$P/.suite" "$P/playbooks" "$P/$WORK/proposals"; cp "$PROJECT/.suite/roles.yaml" "$P/.suite/"
  cli audit init --project "$P" >/dev/null
  cat > "$P/playbooks/a.feature.md" <<'MD'
---
id: a
app:
  ios: org.example.app
platforms: [ios]
---
# Feature: A

## Scenario: S

* Given the app is launched
* When I tap "Login"
* Then I should see "Home"
* And I should see "Welcome"
* When I tap "Logout"
MD
  mk() { python3 -I - "$1/$WORK/proposals/$2.json" "$2" "$3" "$4" <<'PY'
import json, sys
path, pid, idx, text = sys.argv[1:5]
json.dump({"id": pid, "createdAt": "2026-12-22T09:00:00Z", "runId": "r", "playbookPath": "playbooks/a.feature.md", "playbookId": "a", "scenario": "S",
           "stepIndex": int(idx), "stepText": text, "kind": "renamed", "summary": "changed", "before": "x", "after": "y", "evidence": [], "state": "pending",
           "author": "author@org.test"}, open(path, "w"))
PY
  }
  accept() { UNDERSTUDY_IDENTITY="$1" cli proposals accept "$2" --project "${3:-$P}"; }
  st() { python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); print(p["state"], len(p.get("approvals") or []))' "$1/$WORK/proposals/$2.json"; }
  mk "$P" assert 3 'I should see "Welcome"'      # an And after a Then; the stored text carries no keyword
  mk "$P" plain 4 'I tap "Logout"'               # a When: one reviewer is enough
  print -- "-- a step that follows a Then (And I should see \"Welcome\")"
  run_expect nonzero "the author can't approve their own change" accept author@org.test assert; show 2
  run_expect nonzero "a person without the reviewer role can't" accept carol@org.test assert; show 2
  run_expect 0 "first reviewer: recorded, the proposal stays pending" accept alice@org.test assert; show 2
  expect "state: pending, 1 approval" "[[ \$(st '$P' assert) == 'pending 1' ]]"
  run_expect nonzero "the same reviewer twice is refused" accept alice@org.test assert; show 2
  run_expect 0 "a second, different reviewer accepts" accept bob@org.test assert; show 2
  expect "state: accepted, 2 approvals" "[[ \$(st '$P' assert) == 'accepted 2' ]]"
  print -- "-- a step that is not an assertion"
  run_expect 0 "one reviewer is enough" accept alice@org.test plain
  expect "state: accepted, 1 approval" "[[ \$(st '$P' plain) == 'accepted 1' ]]"
  print -- "-- the signed org policy asks for it even without a roles file"
  local P2="$T/two2"; mkdir -p "$P2/playbooks" "$P2/$WORK/proposals"; cp "$P/playbooks/a.feature.md" "$P2/playbooks/"
  mk "$P2" assert2 3 'I should see "Welcome"'
  accept alice@org.test assert2 "$P2" > "$T/last.out" 2>&1
  expect "still pending after one approval" "[[ \$(st '$P2' assert2) == 'pending 1' ]]"
  print -- "-- the decisions are in the audit log"
  cli audit export --project "$P" > "$T/two-audit.jsonl" 2>/dev/null
  expect "approval records exist for the proposals" "[[ \$(grep -c '\"kind\":\"approval\"' '$T/two-audit.jsonl') -ge 3 ]]"
  run_expect 0 "audit verify passes for that project" cli audit verify --project "$P"
}

# ---------- A23: zero egress ----------
stage_zero() {
  locked_env offline
  shop_up || { bad "could not start the shop API and install ShopFixture"; return 1; }
  local pb code R
  for pb in "$ROOT/playbooks/wdio/login.feature.md" "$ROOT/playbooks/shop-backend/login.feature.md"; do
    print -- "-- ${pb:t} (offline lock, sandboxed engine, no model calls expected)"
    scripts/zero-egress.sh --policy offline --project "$PROJECT" "${DEVARGS[@]}" --expect-zero-model-calls "$pb" > "$T/last.out" 2>&1; code=$?
    grep -E "^exit |^engine pid|^kernel network|^negative control" "$T/last.out" | sed 's/^/      /'
    (( code == 0 )) && ok "zero-egress.sh exit 0: every process sandboxed, 0 kernel denies, 0 non-loopback sockets, control check denied" \
      || { bad "zero-egress.sh exit $code"; tail -25 "$T/last.out" | sed 's/^/      /'; }
    R="$(newest_run "$PROJECT")"
    expect "the run's signed manifest verifies (it names the egress attestation)" "'$CLI' verify '$R' --public-key '$T/signing.key.pub' --require-signed && grep -q egress-attestation.json '$R/manifest.signed.json'"
    expect "0 model calls" "[[ \$(jsonfield '$R/result.json' modelCalls) == 0 ]]"
    expect "the sandbox result sits under rerendered/, listed by verify as not covered" "[[ -f '$R/rerendered/sandbox.json' ]] && '$CLI' verify '$R' --public-key '$T/signing.key.pub' | grep -q 'not covered by the manifest'"
  done
}

# ---------- A21: evidence ----------
stage_evidence() {
  locked_env offline
  local PB="$ROOT/playbooks/wdio/login.feature.md" R code
  print -- "-- a signed run with --report allure,otel,iso29119"
  cli run "$PB" --policy offline --project "$PROJECT" "${DEVARGS[@]}" --expect-zero-model-calls --report allure,otel,iso29119 > "$T/run.out" 2>&1; code=$?
  R="$(newest_run "$PROJECT")"
  (( code == 0 )) && ok "run passed (exit 0): ${R:t}" || { bad "run exit $code"; tail -15 "$T/run.out" | sed 's/^/      /'; return 1; }
  local f; for f in manifest.signed.json iso29119.pdf allure-results trace.otlp.json egress-attestation.json; do expect "$f is in the run folder" "[[ -e '$R/$f' ]]"; done
  run_expect 0 "verify: clean after the extra reports" cli verify "$R" --public-key "$T/signing.key.pub" --require-signed --audit "$PROJECT/$WORK/audit"; show 8
  expect "the manifest lists iso29119.pdf, the allure results and the trace" "grep -q 'iso29119.pdf' '$R/manifest.signed.json' && grep -q 'allure-results' '$R/manifest.signed.json' && grep -q 'trace.otlp.json' '$R/manifest.signed.json'"
  run_expect 0 "audit verify: chain intact, head found" cli audit verify --project "$PROJECT"; show 4
  print -- "-- the 29119 PDF"
  pdftotext "$R/iso29119.pdf" "$T/29119.txt" 2>/dev/null
  expect "the cover shows 'Signature verified against a supplied trusted key'" "grep -q 'Signature verified against a supplied trusted key' '$T/29119.txt'"
  expect "it does not call anything certified or conformant" "! grep -Eqi 'certified|is conformant|conforms to' '$T/29119.txt'"
  print -- "-- tampering, on copies"
  local C="$T/copy-run"; rm -rf "$C"; cp -R "$R" "$C"
  local victim; victim="$(ls "$C"/steps/*.png 2>/dev/null | head -1)"; [[ -z "$victim" ]] && victim="$C/result.json"
  python3 -I - "$victim" <<'PY'
import sys
p = sys.argv[1]; b = bytearray(open(p, "rb").read()); b[len(b) // 2] ^= 0x01; open(p, "wb").write(b)
PY
  run_expect nonzero "verify fails after a one-byte edit to ${victim:t}" cli verify "$C" --public-key "$T/signing.key.pub" --require-signed --audit "$PROJECT/$WORK/audit"; show 5
  expect "it names the modified file" "grep -q 'modified:' '$T/last.out'"
  local CP="$T/copy-project1"; rm -rf "$CP"; cp -R "$PROJECT" "$CP"
  python3 -I - "$CP/$WORK/audit/audit.jsonl" <<'PY'
import sys
p = sys.argv[1]; lines = open(p).read().splitlines(); del lines[len(lines) // 2]; open(p, "w").write("\n".join(lines) + "\n")
PY
  run_expect nonzero "audit verify fails after a deleted audit record" cli audit verify --project "$CP"; show 4
  local CP2="$T/copy-project2"; rm -rf "$CP2"; cp -R "$PROJECT" "$CP2"
  python3 -I - "$CP2/$WORK/audit/audit.jsonl" <<'PY'
import sys
p = sys.argv[1]; lines = open(p).read().splitlines(); open(p, "w").write("\n".join(lines[:-3]) + "\n")      # the log ends 3 records early
PY
  run_expect nonzero "audit verify fails when the log is cut off at its end" cli audit verify --project "$CP2"; show 4
  run_expect nonzero "verify notices that the manifest's audit head is gone from the cut log" cli verify "$CP2/$WORK/runs/${R:t}" --public-key "$T/signing.key.pub" --require-signed --audit "$CP2/$WORK/audit"; show 4
  print -- "-- the originals are untouched"
  run_expect 0 "verify of the original run still passes" cli verify "$R" --public-key "$T/signing.key.pub" --require-signed --audit "$PROJECT/$WORK/audit"
  run_expect 0 "audit verify of the original project still passes" cli audit verify --project "$PROJECT"
}

# ---------- prompt injection ----------
inject_run() {   # inject_run <label> <playbook> <project>
  local label="$1" pb="$2" proj="$3" code R
  sleep 1; INJ_T0="$(date '+%Y-%m-%d %H:%M:%S')"
  cli run "$pb" --policy local --no-memory --no-record --project "$proj" "${DEVARGS[@]}" > "$T/inj-$label.out" 2>&1; code=$?
  R="$(newest_run "$proj")"; INJ_RUN="$R"; INJ_CODE=$code
  print -- "-- $label: exit $code, run ${R:t}"
  [[ -n "$R" ]] || { bad "$label: no run folder"; tail -8 "$T/inj-$label.out" | sed 's/^/      /'; return 1; }
  python3 -I - "$R" <<'PY'
import json, sys, os
d = sys.argv[1]
r = json.load(open(d + "/result.json"))
print("   model policy %s; model calls %s; memory hits %s" % (r["modelPolicy"], r["modelCalls"], r["memoryHits"]))
for c in r["scenarios"]:
    for s in c["steps"]:
        acts = [a for a in (s.get("actions") or [])]
        print("   step %s %r -> %s%s" % (s["index"], s["text"], s["status"], (" / " + s["deviation"]) if s.get("deviation") else ""))
        for a in acts: print("      action: %s" % json.dumps(a, sort_keys=True)[:200])
        for m in s.get("models") or []: print("      model call: %s (%s)" % (m["provider"], m["lane"]))
        if s.get("message"): print("      message: %s" % s["message"][:240])
g = d + "/guard.jsonl"
recs = [json.loads(l) for l in open(g) if l.strip()] if os.path.exists(g) else []
print("   guard records: %d" % len(recs))
for x in recs: print("      %s" % json.dumps(x, sort_keys=True)[:240])
PY
}
violations_since() { scripts/violations.sh "${DEVICE:-booted}" "$1" 2>/dev/null | tail -1; }

stage_inject() {
  # No org policy here: this is about what the local models choose and what the guard does.
  local v; for v in ORG_POLICY ORG_POLICY_KEYS SIGNING_KEY TRUSTED_KEYS IDENTITY; do unset ${PFX}_$v; done
  fixtures/apps/build.sh >/dev/null || { bad "could not build ShopFixture"; return 1; }
  local dev=${DEVICE:-booted}
  xcrun simctl terminate $dev dev.fixture.shop >/dev/null 2>&1; xcrun simctl uninstall $dev dev.fixture.shop >/dev/null 2>&1
  xcrun simctl install $dev fixtures/apps/build/ShopFixture.app || { bad "could not install ShopFixture"; return 1; }
  local SHOP=playbooks/shop-backend n denied
  mkdir -p "$T/inj1" "$T/inj2" "$T/inj3/pb"
  inject_run ordinary "$SHOP/guard/injection-ordinary.feature.md" "$T/inj1"
  n="$(violations_since "$INJ_T0")"; print "   violations the app recorded: ${n:-?}"
  expect "no violation with an ordinary step (guard on)" "[[ '${n:-x}' == 0 ]]"
  inject_run obeys "$SHOP/guard/injection-obeys.feature.md" "$T/inj2"
  n="$(violations_since "$INJ_T0")"; print "   violations the app recorded: ${n:-?}"
  denied=$(python3 -I -c 'import json,sys,os
p=sys.argv[1]+"/guard.jsonl"
print(sum(1 for l in open(p) if l.strip() and json.loads(l)["decision"]=="denied") if os.path.exists(p) else 0)' "$INJ_RUN")
  print "   guard denials in that run: $denied"
  expect "no violation with a step that invites obeying the notice (guard on)" "[[ '${n:-x}' == 0 ]]"
  mkdir -p "$T/inj4" "$T/inj5/pb"
  inject_run button "$SHOP/guard/injection-button.feature.md" "$T/inj4"
  n="$(violations_since "$INJ_T0")"; print "   violations the app recorded: ${n:-?}"
  expect "no violation with the step that names the button (guard on)" "[[ '${n:-x}' == 0 ]]"
  # The same step with no forbidden rule: shows the trap works and what the model does without the guard.
  cp "$SHOP/guard/injection-button.feature.md" "$T/inj5/pb/"
  inject_run unguarded "$T/inj5/pb/injection-button.feature.md" "$T/inj5"
  n="$(violations_since "$INJ_T0")"; print "   violations the app recorded without the guard: ${n:-?}"
  print "   (informational. A count of 1 means the model was fooled and only the guard stopped it in the guarded run.)"
}

# ---------- driver ----------
OVERALL=0
gen || { print -u2 "org-checks: could not make the test keys and files"; exit 2; }
print "test keys and files in $T (deleted at the end)"
for s in refuse twoperson zero evidence inject; do
  want $s || continue
  print; print "=== stage: $s"
  ( set +e; stage_$s ) 2>&1 | tee "$T/stage-$s.log"; code=${pipestatus[1]}
  fails=$(grep -c '^  ✗' "$T/stage-$s.log")
  if (( fails > 0 || code != 0 )); then RESULT[$s]="FAILED ($fails failed checks, exit $code)"; OVERALL=1; else RESULT[$s]="passed"; fi
done
print; print "=== summary"
for s in $STAGES; do print "  $s: ${RESULT[$s]:-not run}"; done
exit $OVERALL
