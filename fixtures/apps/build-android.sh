#!/bin/zsh
# Builds OrderFixture.apk (debuggable) into fixtures/apps/build/ with the Android SDK and a JDK, no Gradle. See companion/android/build.sh.
set -eu
cd "$(dirname "$0")"
export JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}
SDK=${ANDROID_HOME:-$HOME/Library/Android/sdk}
BT=$SDK/build-tools/37.0.0; JAR=$SDK/platforms/android-37.0/android.jar
KEY=build/debug.keystore; B=$(mktemp -d); trap 'rm -rf "$B"' EXIT; mkdir -p build
$JAVA_HOME/bin/javac -source 17 -target 17 -Xlint:-options -cp $JAR -d $B/classes OrderFixture/src/*.java
$BT/d8 --min-api 26 --lib $JAR --output $B $B/classes/dev/fixture/order/*.class
$BT/aapt2 link -o $B/a.apk -I $JAR --manifest OrderFixture/AndroidManifest.xml --min-sdk-version 26 --target-sdk-version 36
(cd $B && zip -q a.apk classes.dex)
$BT/zipalign -f 4 $B/a.apk $B/b.apk
[ -f $KEY ] || $JAVA_HOME/bin/keytool -genkeypair -keystore $KEY -storepass android -keypass android -alias debug -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=debug" >/dev/null 2>&1
$BT/apksigner sign --ks $KEY --ks-pass pass:android --key-pass pass:android --out build/OrderFixture.apk $B/b.apk
rm -f build/OrderFixture.apk.idsig
echo "$PWD/build/OrderFixture.apk"
