#!/usr/bin/env bash
set -euo pipefail
src="$(cd "$(dirname "$0")" && pwd)"
cd "$1"
bt="$(find "$ANDROID_HOME/build-tools" -mindepth 1 -maxdepth 1 -type d | grep -E '/[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1)"
sdk="$(find "$ANDROID_HOME/platforms" -name android.jar | grep -E '/android-[0-9]+/android.jar$' | sort -V | tail -1)"
mkdir classes
javac --release 11 -classpath "$sdk" -d classes "$src/Probe.java"
"$bt/d8" --min-api 30 --lib "$sdk" --output . classes/org/docsgrid/nomediaprobe/*.class
"$bt/aapt2" link -I "$sdk" --manifest "$src/AndroidManifest.xml" -o probe.apk
zip -q probe.apk classes.dex
keytool -genkeypair -keystore ephemeral.jks -alias probe -storepass disposable -keypass disposable -keyalg RSA -dname CN=Emulator -validity 2
"$bt/apksigner" sign --ks ephemeral.jks --ks-pass pass:disposable probe.apk
adb install probe.apk
