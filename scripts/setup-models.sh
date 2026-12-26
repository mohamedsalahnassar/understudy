#!/bin/zsh
# Installs what the `local` model policy needs: a Python 3.12 environment with the packages of
# sidecar/requirements.txt, the tree/judge model (into the Hugging Face cache) and the vision model (converted to
# 4-bit MLX). Safe to run again: what is already there is kept, and nothing is deleted or replaced.
#
#   scripts/setup-models.sh
#   <CLI NAME>_SUPPORT_DIR=<dir> scripts/setup-models.sh   # install elsewhere, e.g. to try this script. The program
#                                                          # itself always looks in the default folder.
set -euo pipefail

ROOT="${0:A:h:h}"
brand() { plutil -extract "$1" raw -o - "$ROOT/config/brand.json"; }
PREFIX="${$(brand cliName):u}"; OVERRIDE="${PREFIX//-/_}_SUPPORT_DIR"
SUPPORT="${(P)OVERRIDE:-$HOME/Library/Application Support/$(brand supportDirName)}"
SUPPORT="${SUPPORT:a}"

TREE_MODEL="mlx-community/Qwen3-VL-2B-Instruct-4bit"
VISION_SOURCE="Tongyi-MAI/MAI-UI-2B"
VISION="$SUPPORT/models/MAI-UI-2B-4bit"
VENV="$SUPPORT/venv"
PY="$VENV/bin/python"
REQUIREMENTS="$ROOT/sidecar/requirements.txt"

say() { print -r -- "==> $*"; }
die() { print -ru2 -- "setup-models: $*"; exit 1; }
is_312() { "$1" -I -c 'import sys; sys.exit(sys.version_info[:2] != (3, 12))' 2>/dev/null; }

[[ "$(uname -sm)" == "Darwin arm64" ]] || die "the local models need a Mac with Apple silicon"
mkdir -p "$SUPPORT/models"
say "installing into $SUPPORT"

# 0. Org policy lock: downloads are egress. When a policy may be present, the CLI's egress gate decides first.
POLICY_VAR="${PREFIX//-/_}_ORG_POLICY"
if [[ -n "${(P)POLICY_VAR:-}" || -e "$HOME/Library/Application Support/$(brand supportDirName)/org-policy.json" \
      || -e "/Library/Managed Preferences/$(brand bundleIdentifier).plist" ]]; then
  CLI="${CLI:-$ROOT/.build/release/$(brand cliName)}"
  [[ -x "$CLI" ]] || die "an org policy may be present and there is no CLI to check it at $CLI; build it first (swift build -c release) or set CLI"
  for host in pypi.org huggingface.co; do
    "$CLI" policy check modelDownload "$host" || die "the org policy does not allow downloads from $host: install from an internal mirror or an offline bundle"
  done
fi

# 1. Python environment
if [[ -e "$VENV" ]]; then
  [[ -x "$PY" ]] && is_312 "$PY" || die "$VENV exists but is not a working Python 3.12 environment; move it away and run again"
  say "Python environment: already there"
elif command -v uv >/dev/null; then
  say "creating the Python environment with uv"
  uv venv --python 3.12 "$VENV"
elif command -v python3.12 >/dev/null; then
  say "creating the Python environment with python3.12"
  python3.12 -m venv "$VENV"
else
  die "install uv (https://docs.astral.sh/uv/) or Python 3.12, then run again"
fi

# 2. Packages (a no-op when the pinned versions are installed)
say "installing packages"
if command -v uv >/dev/null; then
  uv pip install --python "$PY" -r "$REQUIREMENTS"
else
  "$PY" -I -m pip install -r "$REQUIREMENTS" || die "pip failed (an environment made by uv has no pip: install uv)"
fi

# 3. Tree and judge model (Hugging Face cache; only missing files are fetched)
say "downloading $TREE_MODEL (about 1.7 GB the first time)"
"$PY" -I -c 'import sys; from huggingface_hub import snapshot_download; print(snapshot_download(sys.argv[1]))' "$TREE_MODEL"

# 4. Vision model. It is converted next to its final place and moved there only when complete.
if [[ -d "$VISION" ]]; then
  [[ -f "$VISION/config.json" ]] && ls "$VISION"/*.safetensors >/dev/null 2>&1 \
    || die "$VISION exists but is incomplete; move it away and run again"
  say "vision model: already there"
else
  say "converting $VISION_SOURCE to 4-bit (downloads about 4 GB the first time)"
  WORK="$(mktemp -d "$SUPPORT/models/.converting.XXXXXX")"
  trap 'rm -rf "$WORK"' EXIT
  "$PY" -I -m mlx_vlm convert --hf-path "$VISION_SOURCE" --mlx-path "$WORK/model" -q --q-bits 4 --q-group-size 64
  mv "$WORK/model" "$VISION"
fi

say "done: the local models are installed in $SUPPORT"
