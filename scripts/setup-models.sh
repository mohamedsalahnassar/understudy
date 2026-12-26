#!/bin/zsh
# Installs what the `local` model policy needs: a Python 3.12 environment with the packages of sidecar/requirements.txt, and the two
# models, ready to use, from this project's own release. Safe to run again: what is already there is kept, a broken download goes on
# where it stopped, and nothing is deleted or replaced.
#
#   scripts/setup-models.sh
#   <CLI NAME>_MODELS_FROM=<folder or URL>   take the two .tar files from there (a Mac without internet, an internal mirror)
#   <CLI NAME>_SUPPORT_DIR=<folder>          install elsewhere, e.g. to try this script. The program itself always looks in the default folder.
set -euo pipefail

ROOT="${0:A:h:h}"
brand() { plutil -extract "$1" raw -o - "$ROOT/config/brand.json"; }
PREFIX="${$(brand cliName):u}"; PREFIX="${PREFIX//-/_}"
OVERRIDE="${PREFIX}_SUPPORT_DIR"; FROM="${PREFIX}_MODELS_FROM"
SUPPORT="${(P)OVERRIDE:-$HOME/Library/Application Support/$(brand supportDirName)}"
SUPPORT="${SUPPORT:a}"
LOCK="$ROOT/config/models.lock.json"
lock() { plutil -extract "$1" raw -o - "$LOCK"; }
BASE="${(P)FROM:-$(lock release)}"
VENV="$SUPPORT/venv"; PY="$VENV/bin/python"
REQUIREMENTS="$ROOT/sidecar/requirements.txt"
UV_VERSION=0.14.0; UV_SHA=9f29a3f22aff771cb5695eb5e3f77e359177e6d09ea0278b0aa3928ec6b63fb1

say() { print -r -- "==> $*"; }
die() { print -ru2 -- "setup-models: $*"; exit 1; }
is_312() { "$1" -I -c 'import sys; sys.exit(sys.version_info[:2] != (3, 12))' 2>/dev/null; }
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }

[[ "$(uname -sm)" == "Darwin arm64" ]] || die "the local models need a Mac with Apple silicon"
mkdir -p "$SUPPORT/models"
say "installing into $SUPPORT"

# 0. Org policy lock: downloads are egress. When a policy may be present, the CLI's egress gate decides first.
POLICY_VAR="${PREFIX}_ORG_POLICY"
if [[ -n "${(P)POLICY_VAR:-}" || -e "$HOME/Library/Application Support/$(brand supportDirName)/org-policy.json" \
      || -e "/Library/Managed Preferences/$(brand bundleIdentifier).plist" ]]; then
  CLI="${CLI:-$ROOT/.build/release/$(brand cliName)}"
  [[ -x "$CLI" ]] || die "an org policy may be present and there is no CLI to check it at $CLI; build it first (swift build -c release) or set CLI"
  HOSTS=(pypi.org); [[ "$BASE" == http* ]] && HOSTS+=("${${BASE#*://}%%/*}")
  [[ "$BASE" == https://github.com/* ]] || command -v uv python3.12 >/dev/null || HOSTS+=(github.com)
  for host in $HOSTS; do
    "$CLI" policy check modelDownload "$host" || die "the org policy does not allow downloads from $host: use an internal mirror or a folder (${FROM}=…)"
  done
fi

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

# 1. Python environment. Without uv or Python 3.12, uv is fetched for this one use and not kept.
if [[ ! -x "$PY" ]] && ! command -v uv >/dev/null && ! command -v python3.12 >/dev/null; then
  say "fetching uv $UV_VERSION to set up Python"
  curl -fsSL -o "$TMP/uv.tar.gz" "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-aarch64-apple-darwin.tar.gz"
  [[ "$(sha "$TMP/uv.tar.gz")" == "$UV_SHA" ]] || die "uv does not match its checksum"
  tar -xzf "$TMP/uv.tar.gz" -C "$TMP"; path=("$TMP/uv-aarch64-apple-darwin" $path)
fi
if [[ -e "$VENV" ]]; then
  [[ -x "$PY" ]] && is_312 "$PY" || die "$VENV exists but is not a working Python 3.12 environment; move it away and run again"
  say "Python environment: already there"
elif command -v uv >/dev/null; then
  say "creating the Python environment"
  uv venv -q --python 3.12 "$VENV"
else
  say "creating the Python environment with python3.12"
  python3.12 -m venv "$VENV"
fi
say "installing packages"         # does nothing when the pinned versions are there
if command -v uv >/dev/null; then
  uv pip install -q --python "$PY" -r "$REQUIREMENTS"
else
  "$PY" -I -m pip install -q -r "$REQUIREMENTS" || die "pip failed (an environment made by uv has no pip: install uv)"
fi

# 2. The models: download, compare with the checksum in config/models.lock.json, unpack next to the final place, move there when complete.
COUNT="$(lock models)"
for (( i = 0; i < COUNT; i++ )); do
  NAME="$(lock models.$i.name)"; DEST="$SUPPORT/models/$NAME"
  if [[ -d "$DEST" ]]; then
    [[ -f "$DEST/config.json" && -f "$DEST/model.safetensors" ]] || die "$DEST exists but is incomplete; move it away and run again"
    say "$NAME: already there"; continue
  fi
  TAR="$NAME.tar"; BYTES="$(lock models.$i.archive.bytes)"; WANT="$(lock models.$i.archive.sha256)"
  if [[ "$BASE" == http* ]]; then
    PART="$SUPPORT/models/.$TAR.part"
    say "$NAME: downloading $(( BYTES / 1000000 )) MB"
    [[ -f "$PART" && "$(stat -f %z "$PART")" == "$BYTES" ]] || curl -fL --progress-bar --retry 3 -C - -o "$PART" "$BASE/$TAR"
  else
    PART="$BASE/$TAR"; [[ -f "$PART" ]] || die "$PART is not there"
  fi
  if [[ "$(sha "$PART")" != "$WANT" ]]; then
    [[ "$BASE" == http* ]] && rm -f "$PART"
    die "$TAR does not match its checksum; nothing was installed. Run again"
  fi
  WORK="$(mktemp -d "$SUPPORT/models/.unpacking.XXXXXX")"
  tar -xf "$PART" -C "$WORK" && mv "$WORK/$NAME" "$DEST" && rmdir "$WORK"
  [[ "$BASE" == http* ]] && rm -f "$PART"
  say "$NAME: installed"
done

say "done. Check with: $(brand cliName) doctor --verify-models"
