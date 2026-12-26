#!/bin/zsh
# Fetches validation-subject apps and their upstream UI tests into vendor/ (git-ignored).
# Third-party code is never committed. Licences: WebdriverIO native-demo-app + appium-boilerplate are MIT.
#
#   scripts/fetch-subjects.sh                 the demo app and its tests
#   scripts/fetch-subjects.sh --maestro       also Maestro flows: Bluesky (MIT), DuckDuckGo Android (Apache-2.0)
#   scripts/fetch-subjects.sh --xcuitest      also XCUITest suites: Wikipedia iOS (MIT), Sauce Labs my-demo-app-ios
#                                             (NO licence: read it here only; never commit, copy or quote its code)
#
# The extra suites are read by `import maestro|xcuitest`; their apps are not built. Only their test folders are downloaded.
set -euo pipefail
MAESTRO=0; XCUITEST=0
for arg in "$@"; do
  case "$arg" in
    --maestro) MAESTRO=1 ;;
    --xcuitest) XCUITEST=1 ;;
    *) echo "usage: $0 [--maestro] [--xcuitest]" >&2; exit 2 ;;
  esac
done
cd "$(dirname "$0")/.."
mkdir -p vendor/apps
WDIO_VER="${WDIO_VER:-v2.2.0}"
if [[ ! -d vendor/apps/wdio-ios/wdiodemoapp.app ]]; then
  gh release download "$WDIO_VER" -R webdriverio/native-demo-app -p "ios.simulator.wdio.native.app.*.zip" -D vendor/apps --clobber
  mkdir -p vendor/apps/wdio-ios && unzip -oq vendor/apps/ios.simulator.wdio.native.app.*.zip -d vendor/apps/wdio-ios
fi
if [[ "${WITH_ANDROID:-0}" == 1 && ! -f vendor/apps/wdio-android.apk ]]; then
  gh release download "$WDIO_VER" -R webdriverio/native-demo-app -p "android.wdio.native.app.*.apk" -O vendor/apps/wdio-android.apk --clobber
fi
[[ -d vendor/appium-boilerplate ]] || git clone -q --depth 1 https://github.com/webdriverio/appium-boilerplate vendor/appium-boilerplate
[[ -d vendor/native-demo-app ]] || git clone -q --depth 1 https://github.com/webdriverio/native-demo-app vendor/native-demo-app

# tests_of <folder> <repository> <path>…: a shallow clone with only these paths
tests_of() {
  local dir="vendor/$1" url="https://github.com/$2"; shift 2
  if [[ ! -d "$dir" ]]; then
    local tmp="$dir.partial"
    rm -rf "$tmp"
    git clone -q --depth 1 --filter=blob:none --sparse "$url" "$tmp"
    git -C "$tmp" sparse-checkout set --no-cone "$@"
    mv "$tmp" "$dir"
  fi
  echo "$dir: $(git -C "$dir" rev-parse HEAD)"
}
if [[ $MAESTRO == 1 ]]; then
  tests_of bluesky-social-app bluesky-social/social-app /LICENSE /__e2e__/ /.maestro/
  tests_of duckduckgo-android duckduckgo/Android /LICENSE /.maestro/
fi
if [[ $XCUITEST == 1 ]]; then
  tests_of wikipedia-ios wikimedia/wikipedia-ios /LICENSE.txt /WikipediaUITests/ \
    /WMFComponents/Sources/WMFComponents/Utility/AccessibilityIdentifiers.swift
  tests_of my-demo-app-ios saucelabs/my-demo-app-ios /MyDemoAppUITests/
fi
echo "subjects ready:"; ls vendor/apps/wdio-ios; find vendor/appium-boilerplate -name '*.feature' | head
