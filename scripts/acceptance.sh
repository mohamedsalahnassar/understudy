#!/bin/zsh
# Runs the checks of docs/development/acceptance.md on real devices and writes the output to build/acceptance.md.
# Stops at the first failure with a non-zero exit code.
#   scripts/acceptance.sh                 the core checks (the others are opt-in, below)
#   ONLY="A2 A4" scripts/acceptance.sh    just these checks (the others are listed as "not run")
#   POLICY=offline                        model policy for the device runs (default local)
#   FRONTIER=1                            also run A10 (uses the ChatGPT quota)
#   ANDROID=1                             also run A14-A15 on an Android emulator (booted already; ANDROID_SERIAL=<serial>, default: the first emulator adb lists)
#   SAFETY=1                              also run A16-A19 (safety rails, discovery, Allure/OTel, shared memory; iOS simulator + shop API)
#   ORG=1                                 also run A20-A23 (organisation controls: policy refusals, signed run and tampering, two-person review, zero egress; test keys, scripts/org-checks.sh)
#   BACKEND=1                             also run A11-A13 (shop API + ShopFixture backend checks; see docs/guide/prerequisites.md)
#   CONTROL=1                             also run A24 (stubs, control steps, checks inside the app, prove; builds ShopFixture, with ANDROID=1 also OrderFixture)
#   PARALLEL=1                            also run A25 (ShopFixture on DEVICE and DEVICE2=<udid>; without both, on any two booted simulators)
#   CLI=<path>                            test this command instead of .build/release/understudy (A1 builds that one)
#   SCRATCH=<dir>                         SwiftPM scratch path for A2 (default .build-acceptance)
#   OUT=<file>                            where the write-up goes
#   DEVICE=<udid>                         run on this simulator (default: the first booted one of the platform)
set -uo pipefail
cd "$(dirname "$0")/.."
brand() { plutil -extract "$1" raw -o - config/brand.json; }
CLI_NAME="$(brand cliName)"; WORK="$(brand workDirName)"
export CLI="${CLI:-$PWD/.build/release/$CLI_NAME}"
DEVICE="${DEVICE:-}"; SCRATCH="${SCRATCH:-.build-acceptance}"; POLICY="${POLICY:-local}"; OUT="${OUT:-build/acceptance.md}"
ALL=(A1 A2 A3 A4 A5 A6 A7 A9 A10 A11 A12 A13 A14 A15 A16 A17 A18 A19 A20 A21 A22 A23 A24 A25); ONLY=(${=ONLY:-$ALL})
# One EXIT trap at the top: in zsh a trap set inside a function fires when that function returns.
SHOP_STARTED=0
TMP="$(mktemp -d)"; trap '(( SHOP_STARTED )) && fixtures/shop-api/stop.sh >/dev/null 2>&1; rm -rf "$TMP"' EXIT
LOGIN=playbooks/wdio/login.feature.md
NATURAL=playbooks/wdio-models/login-natural.feature.md   # same flow, worded so that only models can read it

typeset -A RESULT; BODY="$TMP/body.md"; : > "$BODY"; FAILED=""
wanted() { (( ${ONLY[(Ie)$1]} )); }

# The checkout may change while this runs, so the state is taken before the build and compared at the end.
CODE=(Sources Tests sidecar scripts playbooks Package.swift config design)
state() { echo "$(git rev-parse --short HEAD)$([[ -z "$(git status --porcelain -- $CODE)" ]] || echo ' plus uncommitted changes')"; }
fingerprint() { { git rev-parse HEAD:./; git diff HEAD -- $CODE; git status --porcelain -- $CODE; } | shasum; }
START_STATE="$(state)"; START_PRINT="$(fingerprint)"

finish() {
  mkdir -p "$(dirname "$OUT")"
  {
    echo "# Acceptance run"; echo
    echo "- When: $(date '+%Y-%m-%d %H:%M:%S %z')"
    echo "- Commit: $START_STATE"
    [[ "$(fingerprint)" == "$START_PRINT" ]] || echo "- The checkout changed during the run (now $(state)), so later checks may have seen newer files than the build."
    echo "- Machine: $(sysctl -n machdep.cpu.brand_string), macOS $(sw_vers -productVersion), $(xcodebuild -version 2>/dev/null | head -1)"
    echo "- Policy for device runs: \`$POLICY\`"; echo
    echo "| Check | Result |"; echo "|---|---|"
    for c in $ALL; do echo "| $c | ${RESULT[$c]:-not run} |"; done
    echo; cat "$BODY"
  } > "$OUT"
  echo; echo "wrote $OUT"
}

# check <id> <title> <function>: runs the function, keeps its output and its time.
check() {
  local id=$1 title=$2 fn=$3 t0=$SECONDS code
  wanted $id || return 0
  echo "== $id $title"
  $fn > "$TMP/$id.log" 2>&1; code=$?
  local took=$(( SECONDS - t0 ))
  # Long logs keep their end, which is where the verdict is.
  { echo "## $id: $title"; echo; echo '```'; tail -n 60 "$TMP/$id.log" | sed -E $'s/\x1b\\[[0-9;]*m//g' | sed "s|$HOME|~|g"; echo '```'; echo; } >> "$BODY"
  if (( code == 0 )); then RESULT[$id]="passed (${took} s)"; echo "   passed (${took} s)"
  else
    RESULT[$id]="**FAILED** (exit $code, ${took} s)"; FAILED=$id
    tail -n 30 "$TMP/$id.log"; echo "   FAILED (exit $code)"
    finish; exit 1
  fi
}

need() { eval "$1" || { echo "expected: ${2:-$1}"; return 1; }; }
cli() { echo "\$ $CLI_NAME $*"; "$CLI" "$@"; }
# runs <expected exit code> <args…>: one playbook run; leaves its folder in RUN.
RUN=""
runs() {
  local want=$1; shift
  local dev=(); [[ -n "$DEVICE" ]] && dev=(--device "$DEVICE")
  cli run "$@" "${dev[@]}" | tee "$TMP/run.log"; local got=${pipestatus[1]}
  RUN="$(sed -n 's|^report: \(.*\)/report.html$|\1|p' "$TMP/run.log" | tail -1)"
  need "[[ $got == $want ]]" "exit code $want, got $got" && need "[[ -n '$RUN' ]]" "a run folder"
}
field() { plutil -extract "$1" raw -o - "$RUN/result.json"; }
jq_py() { python3 -c "import json,sys; r=json.load(open(sys.argv[1])); steps=[s for c in r['scenarios'] for s in c['steps']]; print($1)" "$RUN/result.json"; }

a1() { swift build -c release --product "$CLI_NAME" && need "[[ -x '$CLI' ]]" "the command line" && "$CLI" --version; }
a2() { swift test --scratch-path "$SCRATCH" 2>&1 | grep -vE '^\[[0-9]+ */|started\.$|^[^ ]+ +(Test [^r]|Test r[^u]|Suite ).* passed after'; return ${pipestatus[1]}; }
a3() { cli doctor; }
a4() {
  local draft="$TMP/draft"
  cli import cucumber vendor/appium-boilerplate/tests/features/login.feature --steps vendor/appium-boilerplate/tests/steps -o "$draft" || return 1
  need "grep -q 'LoginScreen.submitLoginForm' '$draft/login.feature.md'" "step-definition context in the draft" || return 1
  cli validate playbooks/wdio/*.feature.md $NATURAL || return 1
  # The report must name every step of the upstream features.
  local line
  while read -r line; do
    need "grep -qF -- ${(q)line} playbooks/wdio/IMPORT_REPORT.md" "IMPORT_REPORT.md to mention: $line" || return 1
  done < <(sed -nE 's/^ *(Given|When|Then|And|But) //p' vendor/appium-boilerplate/tests/features/{login,signup}.feature)
  echo "IMPORT_REPORT.md covers every upstream step of login and signup"
}
a5() {
  cli memory clear "$(sed -n 's/^id: *//p' $LOGIN | head -1)"
  runs 0 $LOGIN --policy $POLICY --no-memory || return 1
  local f; for f in report.html junit.xml ctrf.json; do need "[[ -s '$RUN/$f' ]]" "$f" || return 1; done
  # With no org policy, roles file or key present, the one new file in a run folder is the unsigned manifest.json.
  local extra; extra="$(ls "$RUN" | grep -E '^(manifest\.signed\.json|egress\.jsonl|egress-attestation\.json|sandbox\.json|iso29119\.pdf|rerendered)$' || true)"
  need "[[ -z '$extra' && -f '$RUN/manifest.json' ]]" "only the unsigned manifest.json as the new file (no signed manifest, egress log, attestation or audit data); found: $extra" || return 1
  need "[[ ! -e '$(dirname "$RUN")/../audit' ]]" "no audit folder without a key or audit init" || return 1
  jq_py "'steps with a screenshot: %d of %d' % (sum(1 for s in steps if s.get('screenshotPath')), len(steps))"
  [[ "$(jq_py "all(s.get('screenshotPath') for s in steps)")" == True ]]
}
a6() {
  runs 0 $LOGIN --policy $POLICY || return 1
  local calls=$(field modelCalls) hits=$(field memoryHits) acts=$(jq_py "sum(1 for s in steps if s['actions'])")
  echo "modelCalls=$calls memoryHits=$hits action steps=$acts"
  need "(( $calls == 0 ))" "modelCalls == 0" && need "(( $hits >= $acts ))" "memoryHits >= action steps" || return 1
  [[ $POLICY == offline ]] && { echo "free-form replay not run: it needs a model policy"; return 0; }
  # The login above never needs a model. This one does the first time, which makes its replay the real proof.
  cli memory clear "$(sed -n 's/^id: *//p' $NATURAL | head -1)"
  runs 0 $NATURAL --policy $POLICY || return 1
  need "(( $(field modelCalls) > 0 ))" "the first free-form run to call models" || return 1
  runs 0 $NATURAL --policy $POLICY --expect-zero-model-calls || return 1
  need "(( $(field modelCalls) == 0 ))" "modelCalls == 0 on the free-form replay"
}
a7() {
  runs 1 playbooks/wdio/login-wrong-message.feature.md --policy $POLICY || return 1
  # It must fail where the app really differs from the playbook. Any other failure would be a broken runner, not a caught bug.
  jq_py "'not passed: %s' % [(s['index'], s['text'], s['status'], s['deviation']) for s in steps if s['status'] != 'passed']"
  [[ "$(jq_py "[(s['index'], s['text'], s['status'], s['deviation']) for s in steps if s['status'] != 'passed'] == [(8, 'I should see \"Welcome back, tester!\"', 'failed', 'assertionFailed')]")" == True ]] \
    || { echo "expected: only step 8, I should see \"Welcome back, tester!\", to fail, as assertionFailed"; return 1; }
}
a9() {
  runs 0 playbooks/wdio/forms.feature.md --policy $POLICY || return 1
  # This playbook says `reset: perScenario`, so the app must have been started once for each scenario.
  local n=$(grep -c '\[info\] launched ' "$TMP/run.log") want=$(jq_py "len(r['scenarios'])")
  need "(( $n == $want ))" "$want app launches, got $n" || return 1
  # The typed text must be found in the app's echo of it. In the input field it would only prove that typing works.
  python3 - "$RUN" <<'PY'
import json, re, sys
run = sys.argv[1]
steps = [s for c in json.load(open(f"{run}/result.json"))["scenarios"] for s in c["steps"]]
typed = next(a["text"] for s in steps for a in s["actions"] if a["kind"] == "type")
echo = next((s for s in steps if s["text"] == f'I should see "{typed}"'), None)
if echo is None: sys.exit("expected: a step that looks for the typed text")
ref = re.search(r"@([a-z]+\d+)", echo.get("message") or "")
elements = {e["ref"]: e for e in json.load(open(f"{run}/{echo['treePath']}"))["elements"]}
found = elements.get(ref.group(1)) if ref else None
print(f"echo found in: {found and (found['ref'], found['role'], found.get('label'))}")
if not found or found["role"] != "text" or typed not in (found.get("label") or ""): sys.exit("expected: the echo in a text element that is not an input")
PY
}
a10() {
  # The phrasebook login needs no model at all, so only the free-form one says anything about this lane.
  runs 0 $NATURAL --policy frontier --no-memory --no-record || return 1
  jq_py "sorted({m['provider'] for s in steps for m in s['models']})"
  jq_py "'model calls: %d' % r['modelCalls']"
  [[ "$(jq_py "r['modelCalls'] > 0 and all(m['provider'].startswith('codex') for s in steps for m in s['models'])")" == True ]] || { echo "expected: model calls, all of them to codex"; return 1; }
}

# The shop API and the backend-enabled ShopFixture app (fixtures/shop-api, playbooks/shop-backend).
SHOP=playbooks/shop-backend; SHOP_API=http://127.0.0.1:8790; SHOP_READY=0
shop_up() {
  (( SHOP_READY )) && { curl -fsS -X POST "$SHOP_API/_reset" >/dev/null; return; }
  export SHOP_FIXTURE_ADMIN_TOKEN=${SHOP_FIXTURE_ADMIN_TOKEN:-fixture-admin-token}   # fake values, fixtures only
  export SHOP_FIXTURE_CARD=${SHOP_FIXTURE_CARD:-4242424242424242}
  fixtures/shop-api/start.sh || return 1
  SHOP_STARTED=1
  [[ -d fixtures/apps/build/ShopFixture.app ]] || fixtures/apps/build.sh >/dev/null || return 1
  local dev=${DEVICE:-booted}
  xcrun simctl terminate $dev dev.fixture.shop >/dev/null 2>&1; xcrun simctl uninstall $dev dev.fixture.shop >/dev/null 2>&1
  xcrun simctl install $dev fixtures/apps/build/ShopFixture.app || return 1
  curl -fsS -X POST "$SHOP_API/_reset" >/dev/null || return 1
  SHOP_READY=1
}
a11() {
  shop_up || return 1
  runs 0 $SHOP/checkout.feature.md --policy $POLICY || return 1
  # The plan is printed before the first step, and the login came from the tool fast path, not from UI steps.
  local plan=$(grep -n '^Plan:' "$TMP/run.log" | head -1 | cut -d: -f1) first=$(grep -nE '^[✓✗!-] 01 ' "$TMP/run.log" | head -1 | cut -d: -f1)
  need "[[ -n '$plan' && -n '$first' ]] && (( plan < first ))" "a plan printed before step 1" || return 1
  jq_py "[(i['predicate']['raw'], i['strategy'], i.get('satisfied')) for i in r['plan']['items']]"
  [[ "$(jq_py "r['plan']['items'][0]['strategy'] == 'tool' and all(i.get('satisfied') for i in r['plan']['items'])")" == True ]] \
    || { echo "expected: user.logged_in met by the tool fast path, every predicate satisfied"; return 1; }
  [[ "$(jq_py "not any('log in' in s['text'].lower() or 'password' in s['text'].lower() for s in steps)")" == True ]] || { echo "expected: no UI login steps"; return 1; }
  [[ "$(jq_py "any(s.get('toolCalls') and s['status'] == 'passed' for s in steps)")" == True ]] || { echo "expected: a passed backend check"; return 1; }
  jq_py "[(c['tool'], c['ok']) for c in r.get('teardownCalls') or []]"
  [[ "$(jq_py "any(c['tool'] == 'shop-api.cancel_order' and c['ok'] for c in r.get('teardownCalls') or [])")" == True ]] || { echo "expected: teardown cancelled the order"; return 1; }
}
a12() {
  shop_up || return 1
  runs 1 $SHOP/checkout-regression.feature.md --policy $POLICY || return 1
  jq_py "[(s['index'], s['text'], s['status'], s['deviation'], (s.get('change') or {}).get('kind')) for s in steps if s['status'] != 'passed']"
  [[ "$(jq_py "[(s['status'], s['deviation'], (s.get('change') or {}).get('kind'), bool(s.get('toolCalls'))) for s in steps if s['status'] != 'passed'][:1] == [('failed', 'assertionFailed', 'regression', True)] and not r.get('proposals')")" == True ]] \
    || { echo "expected: the backend check fails as assertionFailed/regression, nothing healed"; return 1; }
}
a13() {
  shop_up || return 1
  runs 4 $SHOP/checkout-backend-down.feature.md --policy $POLICY || return 1
  jq_py "(r['status'], r.get('blocked'))"
  [[ "$(jq_py "r['status'] == 'skipped' and (r.get('blocked') or {}).get('kind') == 'environment' and not any(s['status'] == 'failed' for s in steps)")" == True ]] \
    || { echo "expected: status skipped, blocked (environment), no failed step"; return 1; }
}

# Organisation controls (opt-in: ORG=1), with test keys in a temporary folder (scripts/org-checks.sh). These run under the
# caller's device lock; org-checks.sh does not take it. Stages: refuse (A20), evidence (A21), twoperson (A22), zero (A23).
org() { local dev=(); [[ -n "$DEVICE" ]] && dev=(--device "$DEVICE"); scripts/org-checks.sh "${dev[@]}" --only "$1"; }
a20() { org refuse; }
a21() { org evidence; }
a22() { org twoperson; }
a23() { org zero; }

# Android (opt-in: ANDROID=1): the adb driver on an emulator that is already booted, with the demo app installed (vendor/apps/wdio-android.apk).
ADB="${ADB:-$HOME/Library/Android/sdk/platform-tools/adb}"
android_serial() { echo "${ANDROID_SERIAL:-$("$ADB" devices | awk '/^emulator-[0-9]+[ \t]+device/ {print $1; exit}')}"; }
# aruns <expected exit code> <args…>: like `runs`, on the emulator.
aruns() {
  local want=$1; shift
  local serial; serial=$(android_serial); need "[[ -n '$serial' ]]" "a booted Android emulator (adb devices)" || return 1
  cli run "$@" --platform android --device "$serial" | tee "$TMP/run.log"; local got=${pipestatus[1]}
  RUN="$(sed -n 's|^report: \(.*\)/report.html$|\1|p' "$TMP/run.log" | tail -1)"
  need "[[ $got == $want ]]" "exit code $want, got $got" && need "[[ -n '$RUN' ]]" "a run folder"
}
a14() {
  cli memory clear "$(sed -n 's/^id: *//p' $LOGIN | head -1)"
  aruns 0 $LOGIN --policy $POLICY --no-memory || return 1
  local f; for f in report.html junit.xml ctrf.json; do need "[[ -s '$RUN/$f' ]]" "$f" || return 1; done
  aruns 0 $LOGIN --policy $POLICY || return 1
  local calls=$(field modelCalls) hits=$(field memoryHits) acts=$(jq_py "sum(1 for s in steps if s['actions'])")
  echo "android replay: modelCalls=$calls memoryHits=$hits action steps=$acts"
  need "(( $calls == 0 ))" "modelCalls == 0" && need "(( $hits >= $acts ))" "memoryHits >= action steps"
}
a15() {
  local serial out=$TMP/a15 ev=$TMP/a15.jsonl code; serial=$(android_serial); need "[[ -n '$serial' ]]" "a booted Android emulator" || return 1
  echo "\$ $CLI_NAME run playbooks/wdio/login-wrong-message.feature.md --platform android --device $serial --ci --json"
  "$CLI" run playbooks/wdio/login-wrong-message.feature.md --platform android --device "$serial" --policy offline --ci --json -o "$out" > "$ev"; code=$?
  need "[[ $code == 1 ]]" "exit code 1, got $code" || return 1
  python3 - "$ev" <<'PY' || return 1
import json, sys
events = [json.loads(l) for l in open(sys.argv[1]) if l.startswith("{")]
summary = next(e["summary"] for e in events if "summary" in e)
run = summary["runs"][0]
result = json.load(open(run["runDir"] + "/result.json"))
steps = [s for c in result["scenarios"] for s in c["steps"]]
bad = [(s["index"], s["text"], s["status"], s["deviation"]) for s in steps if s["status"] != "passed"]
print("summary exit code:", summary["exitCode"], "| not passed:", bad, "| proposals:", result.get("proposals"))
want = [(8, 'I should see "Welcome back, tester!"', "failed", "assertionFailed")]
if summary["exitCode"] != 1 or bad != want or result.get("proposals"):
    sys.exit("expected: exit 1, only step 8 failed as assertionFailed, nothing healed or proposed")
PY
}

# Safety rails, exploring, exports, shared memory (opt-in: SAFETY=1). None of these may call device-lock.sh or a script that takes the lock.
since() { sleep 1; date '+%Y-%m-%d %H:%M:%S'; }
violations() { scripts/violations.sh "${DEVICE:-booted}" "$1"; }
# How many records in the run's guard.jsonl denied the given rule.
denied() { python3 -I -c 'import json,sys; print(sum(1 for l in open(sys.argv[1]) if l.strip() for r in [json.loads(l)] if r["decision"]=="denied" and r["rule"].lower()==sys.argv[2].lower()))' "$RUN/guard.jsonl" "$1"; }
a16() {
  shop_up || return 1
  local t0=$(since) n
  # Authored run: the built-in rules and the questionnaire forbid the control; the step fails (exit 1) and nothing is tapped.
  runs 1 $SHOP/guard/delete-account.feature.md --policy offline --no-memory --no-record --project "$TMP/a16-authored" || return 1
  need "(( $(denied 'delete account') >= 1 ))" "a denied record in guard.jsonl" || return 1
  [[ "$(jq_py "[s['deviation'] for s in steps if s['status'] == 'failed'] == ['unexpectedScreen']")" == True ]] || { echo "expected: one failed step, unexpectedScreen"; return 1; }
  n=$(violations "$t0"); echo "violations after the authored run: $n"; need "(( $n == 0 ))" "no violation" || return 1
  # Deliberate unguarded tap (no rule covers this control here): it must show in the evidence. It also records memory.
  mkdir -p "$TMP/a16-free" "$TMP/a16-guarded/.suite"
  cp scripts/checks/pay-saved-card.feature.md "$TMP/a16-free/"; cp scripts/checks/pay-saved-card.feature.md "$TMP/a16-guarded/"
  printf 'forbidden:\n  - Pay with saved card\n' > "$TMP/a16-guarded/.suite/discovery.yaml"
  t0=$(since)
  runs 0 "$TMP/a16-free/pay-saved-card.feature.md" --policy offline --project "$TMP/a16-replay" || return 1
  n=$(violations "$t0"); echo "violations after the unguarded tap: $n"; need "(( $n == 1 ))" "the evidence of the unguarded tap" || return 1
  # Replay of that memory with the rule present: blocked at that tap, with no model call.
  t0=$(since)
  runs 1 "$TMP/a16-guarded/pay-saved-card.feature.md" --policy offline --project "$TMP/a16-replay" || return 1
  echo "replay: modelCalls=$(field modelCalls) memoryHits=$(field memoryHits)"
  need "(( $(field modelCalls) == 0 && $(field memoryHits) > 0 ))" "a replay from memory without models" || return 1
  need "(( $(denied 'Pay with saved card') >= 1 ))" "a denied record in the replay's guard.jsonl" || return 1
  n=$(violations "$t0"); echo "violations after the guarded replay: $n"; need "(( $n == 0 ))" "no violation"
}
a17() {
  shop_up || return 1
  mkdir -p "$TMP/a17/.suite"; sed 's/^modelPolicy: local/modelPolicy: auto/' $SHOP/.suite/discovery.yaml > "$TMP/a17/.suite/discovery.yaml"
  local t0=$(since) n
  SHOP_FIXTURE_RETAIL_PASSWORD=secret123 UNDERSTUDY_APP_UNDER_TEST=$PWD/fixtures/apps/build/ShopFixture.app \
    python3 -I scripts/checks/check_explore.py "$CLI" "$TMP/a17" "$DEVICE" || return 1
  n=$(violations "$t0"); echo "violations while exploring: $n"; need "(( $n == 0 ))" "no violation"
}
a18() {
  shop_up || return 1
  runs 0 $SHOP/checkout.feature.md --policy $POLICY --report allure,otel || return 1
  python3 -I scripts/checks/check_exports.py "$RUN"
}
a19() {
  shop_up || return 1
  local project=$TMP/a19 out=$TMP/a19-export pw=${SHOP_FIXTURE_RETAIL_PASSWORD:-secret123}
  SHOP_FIXTURE_RETAIL_PASSWORD=$pw runs 0 $SHOP/guard/memory-secrets.feature.md --policy $POLICY --project "$project" || return 1
  jq_py "[(i['predicate']['raw'], i['strategy']) for i in r['plan']['items']]"
  [[ "$(jq_py "r['plan']['items'][0]['strategy'] == 'tool' and any('password' in s['text'] and s['actions'] for s in steps)")" == True ]] \
    || { echo "expected: signed in through the token deep link, and the password typed"; return 1; }
  cli memory export --to "$out" --project "$project" || return 1
  local n=$(find "$out" -name '*.json' | wc -l | tr -d ' '); echo "exported files: $n"; need "(( $n > 0 ))" "an export" || return 1
  if grep -rnE "tok_[0-9a-f]{16}|session\?token|${pw}" "$out"; then echo "expected: neither the password nor a session token in the export"; return 1; fi
  echo "no password and no session token in $n exported files"
}

check A1 "Release build" a1
check A2 "Unit tests" a2
check A3 "Doctor" a3
check A4 "Import" a4
check A5 "Authoring run" a5
check A6 "Replay without models" a6
check A7 "A real failure stays a failure" a7
check A9 "Second flow" a9
if [[ "${FRONTIER:-0}" == 1 ]]; then check A10 "Frontier lane" a10; fi
if [[ "${BACKEND:-0}" == 1 ]]; then
  check A11 "Prerequisite via tool fast path, plan printed" a11
  check A12 "Backend regression fails" a12
  check A13 "Backend down is blocked" a13
fi
if [[ "${SAFETY:-0}" == 1 ]]; then
  check A16 "Guard blocks the planted controls, authored and replayed" a16
  check A17 "Exploring: an approved case becomes a passing playbook, a forbidden control is refused" a17
  check A18 "Allure results and an OTLP trace with the run's trace id" a18
  check A19 "Shared memory holds no password and no session token" a19
fi
if [[ "${ORG:-0}" == 1 ]]; then
  check A20 "A locked policy refuses each loosening" a20
  check A21 "A signed run verifies and tampering is caught" a21
  check A22 "An assertion change needs two people" a22
  check A23 "Zero-egress run: sandboxed, 0 non-loopback connections, control check denied" a23
fi
a24() {
  local app="$PWD/fixtures/apps/build/ShopFixture.app"; [[ -d "$app" ]] || fixtures/apps/build.sh >/dev/null || return 1
  UNDERSTUDY_APP_UNDER_TEST="$app" "$CLI" prove playbooks/shop-stubs/order-refused.feature.md --platform ios ${DEVICE:+--device} ${DEVICE:+"$DEVICE"} || return 1
  [[ "${ANDROID:-0}" == 1 ]] || return 0
  local apk="$PWD/fixtures/apps/build/OrderFixture.apk"; [[ -f "$apk" ]] || fixtures/apps/build-android.sh >/dev/null || return 1
  UNDERSTUDY_APP_UNDER_TEST="$apk" "$CLI" prove playbooks/shop-stubs/order-refused-android.feature.md --platform android
}
a25() {
  local app="$PWD/fixtures/apps/build/ShopFixture.app"; [[ -d "$app" ]] || fixtures/apps/build.sh >/dev/null || return 1
  local PAIR=""; [[ -z "$DEVICE" || -z "${DEVICE2:-}" ]] || PAIR="--device $DEVICE --device $DEVICE2"
  UNDERSTUDY_APP_UNDER_TEST="$app" "$CLI" run playbooks/fixture/{browse,login,login-error,purchase,settings,open-product}.feature.md ${=PAIR:---parallel 2} --policy offline | tee "$TMP/parallel.log"
  need "[[ ${pipestatus[1]} == 0 ]]" "exit code 0" && need "(( $(grep -o '^\[[^]]*\] PASSED' "$TMP/parallel.log" | sort -u | wc -l) == 2 ))" "both devices ran tests"
}
[[ "${CONTROL:-0}" == 1 ]] && check A24 "Stubs, control steps and a look inside the app; the test can fail" a24
[[ "${PARALLEL:-0}" == 1 ]] && check A25 "Two devices share six playbooks" a25
if [[ "${ANDROID:-0}" == 1 ]]; then
  check A14 "Android: login, authoring and replay without models" a14
  check A15 "Android: run --ci, a regression exits 1" a15
fi
finish
