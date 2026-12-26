#!/bin/zsh
# Installs dist/ as a user would, over HTTP from this Mac, into a throw-away home folder, and tries it. Publishes nothing.
#   scripts/release/try.sh                   install, setup, validate
#   DEVICE=<udid> scripts/release/try.sh     also run the demo login on that simulator (the demo app has to be there)
set -euo pipefail
ROOT="${0:A:h:h:h}"; DIST="$ROOT/dist"
H="$(mktemp -d)"; H="${H:A}"; P="$H/project"; mkdir -p "$P"
python3 -I -u -m http.server --bind 127.0.0.1 --directory "$DIST" 0 > "$H/port" 2>/dev/null & SERVER=$!
trap 'kill $SERVER 2>/dev/null || true; rm -rf "${H:?}"' EXIT
for _ in {1..50}; do PORT="$(sed -n 's/.*port \([0-9]*\).*/\1/p' "$H/port")"; [[ -n "$PORT" ]] && break; sleep 0.1; done
[[ -n "$PORT" ]] || { echo "no server" >&2; exit 1; }
as() { env HOME="$H" CFFIXED_USER_HOME="$H" UNDERSTUDY_DOWNLOAD="http://127.0.0.1:$PORT" PATH="$H/.local/bin:$PATH" "$@"; }
ok() { echo "✓ $1"; }
no() { echo "✗ $1" >&2; exit 1; }

curl -fsS "http://127.0.0.1:$PORT/install.sh" | as sh >"$H/out"; ok "installs: $(as understudy --version)"
curl -fsS "http://127.0.0.1:$PORT/install.sh" | as sh >/dev/null; ok "installs over itself"

cp "$ROOT/playbooks/wdio/login.feature.md" "$P/"

( cd "$P"; as understudy setup --files-only --explore --agent claude --agent codex >/dev/null )
grep -q '"command" : "understudy"' "$P/.mcp.json" && [[ -f "$P/.claude/skills/understudy-explore/SKILL.md" && -f "$P/.agents/skills/understudy-run/SKILL.md" ]] && ok "sets up a project" || no "setup left something out"
( cd "$P"; as understudy validate login.feature.md >/dev/null ) && ok "validates a playbook"
printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"try","version":"1"}}}' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  | ( cd "$P"; as understudy mcp --explore ) >"$H/tools"
grep -q '"open_app"' "$H/tools" && ok "serves its tools" || no "the server offers no tools"
if [[ -n "${DEVICE:-}" ]]; then
  ( cd "$P"; as understudy setup --no-explore --agent claude; as understudy run login.feature.md --policy offline --device "$DEVICE" ) && ok "runs a test on a simulator"
fi
