#!/usr/bin/env bash
# Builds the APK that is installed by hand: a release build, so it carries its JavaScript inside and
# needs no development server, signed with a throwaway key that is made here the first time.
#
# The key lives in .signing/, out of git. An APK signed with another key does not install over this
# one: the phone asks to uninstall first, and that deletes the logs.
set -euo pipefail
cd "$(dirname "$0")/.."

export EXPO_NO_TELEMETRY=1 CI=1
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Android/Sdk}"

key="$PWD/.signing/test.jks"
if [ ! -f "$key" ]; then
  mkdir -p .signing
  keytool -genkeypair -keystore "$key" -storepass android -keypass android -alias test \
    -keyalg RSA -keysize 2048 -validity 10000 -dname "CN=Test"
fi

npx expo prebuild --platform android --no-install --no-clean

# Android 11 as the oldest spares the native part the branches for phones nobody will test with.
# arm64 is every phone of the last years. Not minified: in a test app a smaller APK is not worth a
# crash that only happens in the release build. Legacy packaging unpacks the native libraries when it
# is installed: without it, React Native does not find them in an emulator that translates arm64, and
# this way the APK that is tried there is the same one that goes to the phone.
nice -n 10 ./android/gradlew -p android :race:testReleaseUnitTest :app:assembleRelease \
  --max-workers=3 --console=plain \
  -Pandroid.minSdkVersion=30 \
  -PreactNativeArchitectures=arm64-v8a \
  -Pandroid.enableMinifyInReleaseBuilds=false \
  -Pexpo.useLegacyPackaging=true \
  -Pandroid.injected.signing.store.file="$key" \
  -Pandroid.injected.signing.store.password=android \
  -Pandroid.injected.signing.key.alias=test \
  -Pandroid.injected.signing.key.password=android

ls -l android/app/build/outputs/apk/release/app-release.apk
