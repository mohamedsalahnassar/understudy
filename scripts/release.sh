#!/bin/zsh
# Makes the files of a release, in dist/: the archive, its checksum, install.sh and a Homebrew formula. Publishes nothing;
# docs/development/releasing.md has the whole procedure.
# Built from a commit in a neutral folder, so neither uncommitted work nor this Mac's paths get into it.
#
#   scripts/release.sh
#   REPO=<owner>/<name>                 the GitHub repository whose release will hold the files (default below)
#   SIGN_ID="Developer ID Application: …"  sign for real. Without it: ad-hoc, which works for installs with curl or Homebrew
#   NOTARY_PROFILE=<name>               also have Apple notarise it (xcrun notarytool store-credentials <name>)
#   REF=<commit>                        something else than HEAD
set -euo pipefail
ROOT="${0:A:h:h}"; cd "$ROOT"
brand() { plutil -extract "$1" raw -o - config/brand.json; }
CLI="$(brand cliName)"; NAME="$(brand productName)"; PREFIX="${CLI:u}"; PREFIX="${PREFIX//-/_}"
VERSION="$(sed -n 's/.*let version = "\(.*\)".*/\1/p' Sources/UnderstudyCore/Brand.generated.swift)"
REF="${REF:-HEAD}"; COMMIT="$(git rev-parse --short "$REF")"
REPO="${REPO:-mohamedsalahnassar/understudy}"; URL="https://github.com/$REPO/releases/download/v$VERSION"
[[ -n "$CLI" && -n "$VERSION" ]] || { echo "release: no name or version" >&2; exit 1; }
[[ "$(uname -m)" == arm64 ]] || { echo "release: needs a Mac with Apple silicon" >&2; exit 1; }

# The build folder stays between releases, so only what changed is compiled again. Everything else is made new each time.
WORK="/private/tmp/$CLI-release"; SRC="$WORK/src"; PKG="$CLI-$VERSION-macos-arm64"; OUT="$ROOT/dist"
mkdir -p "$WORK" "$OUT"
rm -rf "${WORK:?}/src" "${WORK:?}/${PKG:?}"
mkdir -p "$SRC"
git archive "$REF" | tar -x -C "$SRC"

FLAGS=(-c release --scratch-path "$WORK/build" --product "$CLI" -Xswiftc -gnone)
( cd "$SRC" && swift build "${FLAGS[@]}" )
BIN="$(cd "$SRC" && swift build "${FLAGS[@]}" --show-bin-path)"

P="$WORK/$PKG"; mkdir -p "$P/companion" "$P/scripts" "$P/docs" "$P/config"
cp "$BIN/$CLI" "$P/$CLI"; strip -x "$P/$CLI"
cp -R "$SRC/companion/ios" "$P/companion/ios"
APK="${APK:-$ROOT/companion/android/build/companion.apk}"
if [[ -f "$APK" ]]; then cp "$APK" "$P/companion.apk"; else echo "warning: no Android companion ($APK); Android will be slower. Build it with companion/android/build.sh" >&2; fi
rsync -a --exclude __pycache__ --exclude .venv --exclude venv "$SRC/sidecar" "$P/"
cp "$SRC/scripts/setup-models.sh" "$P/scripts/"
cp "$SRC/config/models.lock.json" "$P/config/"
cp "$SRC/config/brand.json" "$P/config/brand.json"
cp -R "$SRC/skills" "$P/skills"
cp -R "$SRC/docs/guide" "$P/docs/guide"
cp "$SRC/LICENSE" "$SRC/CHANGELOG.md" "$P/"
{
  echo "$NAME contains the following open-source software."
  for d in Yams swift-argument-parser; do
    f=("$WORK/build/checkouts/$d"/LICENSE*(N)); echo; echo "== $d"; echo; cat "$f[1]"
  done
} > "$P/THIRD-PARTY-NOTICES.txt"
cp -R "$SRC/config/model-notices" "$P/config/"
sed -e "s|__CLI__|$CLI|g; s|__VERSION__|$VERSION|g; s|__URL__|$URL|g; s|__PREFIX__|$PREFIX|g; s|__NAME__|$NAME|g" "$SRC/scripts/release/install.sh" > "$P/install.sh"
chmod +x "$P/install.sh"

# Nothing of the developer's may go out.
if grep -rqaF "$(id -un)" "$P"; then echo "release: these files name this Mac's user:" >&2; grep -rlaF "$(id -un)" "$P" >&2; exit 1; fi

if [[ -n "${SIGN_ID:-}" ]]; then codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$P/$CLI"
else codesign --force --sign - "$P/$CLI"; echo "note: signed ad-hoc; for a download by browser set SIGN_ID and NOTARY_PROFILE"; fi
codesign --verify --strict "$P/$CLI"
"$P/$CLI" --version >/dev/null
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  ditto -c -k --keepParent "$P" "$WORK/notarise.zip"
  xcrun notarytool submit "$WORK/notarise.zip" --keychain-profile "$NOTARY_PROFILE" --wait
fi

TAR="$OUT/$PKG.tar.gz"
COPYFILE_DISABLE=1 tar --uid 0 --gid 0 --uname root --gname wheel -czf "$TAR" -C "$WORK" "$PKG"
SHA="$(shasum -a 256 "$TAR" | cut -d' ' -f1)"
echo "$SHA  $PKG.tar.gz" > "$TAR.sha256"
cp "$P/install.sh" "$OUT/install.sh"
cat > "$OUT/$CLI.rb" <<RUBY
class ${(C)CLI//-/} < Formula
  desc "Mobile UI tests that a coding agent writes and a Mac repeats"
  homepage "https://github.com/$REPO"
  url "$URL/$PKG.tar.gz"
  version "$VERSION"
  sha256 "$SHA"
  license "MIT"
  depends_on arch: :arm64
  depends_on macos: :sequoia

  def install
    libexec.install Dir["*"]
    (bin/"$CLI").write_env_script libexec/"$CLI", ${PREFIX}_LAUNCHER: HOMEBREW_PREFIX/"bin/$CLI"
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/$CLI --version")
  end
end
RUBY
echo "$VERSION ($COMMIT) in $OUT:"; (cd "$OUT" && ls -lh "$PKG.tar.gz" "$PKG.tar.gz.sha256" install.sh "$CLI.rb" | awk '{print "  "$9, $5}')
