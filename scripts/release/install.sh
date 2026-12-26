#!/bin/sh
# Installs __NAME__ __VERSION__ for this user. No administrator, nothing outside the two folders below.
#
#   curl -fsSL __URL__/install.sh | sh
#   ./install.sh                         from the unpacked archive
#
# Program: ~/.local/share/__CLI__/<version>   Command: ~/.local/bin/__CLI__
# To remove it: delete both. What __NAME__ keeps for itself is in ~/Library/Application Support/__NAME__.
set -eu
URL="${__PREFIX___DOWNLOAD:-__URL__}"
PKG="__CLI__-__VERSION__-macos-arm64"
SHARE="${HOME:?}/.local/share/__CLI__"; BIN="$HOME/.local/bin"; TO="$SHARE/__VERSION__"

[ "$(uname -sm)" = "Darwin arm64" ] || { echo "__NAME__ needs a Mac with Apple silicon." >&2; exit 1; }
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ] || { echo "__NAME__ needs macOS 15 or later." >&2; exit 1; }

HERE="$(cd "$(dirname "$0")" 2>/dev/null && pwd || true)"
TMP="$(mktemp -d)"; trap 'rm -rf "${TMP:?}"' EXIT
if [ -n "$HERE" ] && [ -x "$HERE/__CLI__" ] && [ -d "$HERE/skills" ]; then FROM="$HERE"
else
  echo "Downloading __NAME__ __VERSION__"
  curl -fsSL "$URL/$PKG.tar.gz" -o "$TMP/$PKG.tar.gz"
  curl -fsSL "$URL/$PKG.tar.gz.sha256" -o "$TMP/$PKG.tar.gz.sha256"
  (cd "$TMP" && shasum -a 256 -c "$PKG.tar.gz.sha256" >/dev/null) || { echo "The download is damaged or was changed. Nothing was installed." >&2; exit 1; }
  tar -xzf "$TMP/$PKG.tar.gz" -C "$TMP"
  FROM="$TMP/$PKG"
fi

# Beside the old one first, so that a broken copy never replaces a working one.
mkdir -p "$SHARE" "$BIN"
NEW="$(mktemp -d "$SHARE/.new-XXXXXX")"
cp -R "$FROM/." "$NEW/"
"$NEW/__CLI__" --version >/dev/null
if [ -e "$TO" ]; then mv "$TO" "$TMP/old"; fi
chmod 755 "$NEW"; mv "$NEW" "$TO"
printf '#!/bin/sh\nexport __PREFIX___LAUNCHER="%s"\nexec "%s" "$@"\n' "$BIN/__CLI__" "$TO/__CLI__" > "$BIN/.__CLI__.new"
chmod 755 "$BIN/.__CLI__.new"; mv "$BIN/.__CLI__.new" "$BIN/__CLI__"

echo "Installed __NAME__ __VERSION__: $BIN/__CLI__"
case ":$PATH:" in *":$BIN:"*) ;; *) echo "Add it to your PATH:  echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> ~/.zshrc && exec zsh";; esac
echo "Next, in your project's folder:  __CLI__ setup"
