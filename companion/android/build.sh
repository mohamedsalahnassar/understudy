#!/bin/zsh
# Builds companion/android/build/companion.apk with plain javac -> d8 -> aapt2 -> zipalign -> apksigner (no Gradle).
# Package id and label come from config/brand.json: "<bundleIdentifier>.companion" ('-' becomes '_', which Android requires).
# The debug key is generated into build/ and never committed.
set -eu
cd "$(dirname "$0")"
ROOT=$(cd ../.. && pwd)
export JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}
SDK=${ANDROID_HOME:-$HOME/Library/Android/sdk}
BT=$SDK/build-tools/37.0.0; JAR=$SDK/platforms/android-37.0/android.jar
JAVAC=$JAVA_HOME/bin/javac; KEYTOOL=$JAVA_HOME/bin/keytool
VERSION=3   # bump with every protocol or behaviour change; the host reinstalls when ping reports another number
brand() { plutil -extract "$1" raw -o - "$ROOT/config/brand.json"; }
PACKAGE="$(brand bundleIdentifier | tr '-' '_').companion"; LABEL="$(brand productName)"
B=build; find $B -mindepth 1 -not -name debug.keystore -delete 2>/dev/null || true; mkdir -p $B/gen $B/classes $B/dex $B/res   # the debug key stays, so an installed companion can be updated in place
for f in src/companion/*.java; do mkdir -p $B/gen/companion; sed "s/@VERSION@/$VERSION/g" $f > $B/gen/companion/$(basename $f); done
sed -e "s/@PACKAGE@/$PACKAGE/g" -e "s/@VERSION@/$VERSION/g" -e "s/@LABEL@/$LABEL/g" AndroidManifest.xml.in > $B/AndroidManifest.xml
$JAVAC -source 17 -target 17 -Xlint:-options -cp $JAR -d $B/classes $B/gen/companion/*.java
$BT/d8 --release --min-api 26 --lib $JAR --output $B/dex $B/classes/companion/*.class
$BT/aapt2 compile --dir res -o $B/res.zip
$BT/aapt2 link -o $B/unsigned.apk -I $JAR --manifest $B/AndroidManifest.xml --min-sdk-version 26 --target-sdk-version 36 $B/res.zip
(cd $B/dex && zip -q -j ../unsigned.apk classes.dex)
$BT/zipalign -f 4 $B/unsigned.apk $B/aligned.apk
[ -f $B/debug.keystore ] || $KEYTOOL -genkeypair -keystore $B/debug.keystore -storepass android -keypass android -alias debug \
  -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=debug" >/dev/null 2>&1
$BT/apksigner sign --ks $B/debug.keystore --ks-pass pass:android --key-pass pass:android --out $B/companion.apk $B/aligned.apk
rm -f $B/unsigned.apk $B/aligned.apk
echo "built $PWD/$B/companion.apk ($PACKAGE, version $VERSION)"
