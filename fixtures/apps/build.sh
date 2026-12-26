#!/bin/sh
# Builds ShopFixture.app for the iOS simulator into fixtures/apps/build/ with nothing but Xcode.
set -eu
cd "$(dirname "$0")"
OUT=build/ShopFixture.app
rm -rf "$OUT"; mkdir -p "$OUT"
xcrun --sdk iphonesimulator swiftc -parse-as-library -O -target arm64-apple-ios17.0-simulator \
  -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" ShopFixture/*.swift -lsqlite3 -o "$OUT/ShopFixture"
cat > "$OUT/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.fixture.shop</string>
<key>CFBundleExecutable</key><string>ShopFixture</string>
<key>CFBundleName</key><string>ShopFixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleVersion</key><string>1</string>
<key>MinimumOSVersion</key><string>17.0</string>
<key>CFBundleURLTypes</key><array><dict>
<key>CFBundleURLName</key><string>dev.fixture.shop</string>
<key>CFBundleURLSchemes</key><array><string>shopfixture</string></array>
</dict></array>
<key>UIDeviceFamily</key><array><integer>1</integer></array>
<key>UILaunchScreen</key><dict/>
<key>UISupportedInterfaceOrientations</key><array><string>UIInterfaceOrientationPortrait</string></array>
</dict></plist>
PLIST
codesign --force --sign - "$OUT" >/dev/null
echo "$PWD/$OUT"
