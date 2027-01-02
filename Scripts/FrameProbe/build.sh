#!/bin/bash
# Build a disposable, locally signed test APK without installing it on any device.
set -euo pipefail
cd "$(dirname "$0")/../.."
src="$PWD/Scripts/FrameProbe"
sdk=${ANDROID_HOME:?Set ANDROID_HOME to an SDK with Android 35 and build-tools 35.0.0}
tools="$sdk/build-tools/35.0.0"
jar="$sdk/platforms/android-35/android.jar"
mkdir -p .build
work=$(mktemp -d "$PWD/.build/frame-probe.XXXXXX")
cd "$work"
mkdir classes
javac --release 8 -cp "$jar" -d classes "$src/Probe.java"
"$tools/d8" --lib "$jar" --min-api 28 classes/dev/island/frameprobe/*.class
"$tools/aapt2" link -I "$jar" --manifest "$src/AndroidManifest.xml" -o probe.apk
zip -q probe.apk classes.dex
"$tools/zipalign" -f 4 probe.apk aligned.apk
keytool -genkeypair -keystore test.p12 -storepass android -keyalg RSA -alias probe -dname CN=FrameProbe -validity 7
"$tools/apksigner" sign --ks test.p12 --ks-pass pass:android --out FrameProbe.apk aligned.apk
"$tools/apksigner" verify FrameProbe.apk
echo "$work/FrameProbe.apk"
