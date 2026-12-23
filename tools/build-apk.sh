#!/usr/bin/env bash
# Builds the APK that is installed by hand (`adb install -r`): a release build, so it carries its JavaScript
# inside and needs no development server.
#
#   npm run apk                                          # the real app, for live.hudsn.app
#   PHONE_TEST_URL=http://10.0.2.2:3100 npm run apk      # a test build, another app with its own id
#
# It is signed with a key that never changes: an APK signed with another one does not install over it, the
# phone asks to uninstall first, and that unlinks it. The key lives out of git, in .superpowers/phone-signing/
# of the main checkout or wherever PHONE_SIGNING says, and is made there the first time. Lose it and the
# next version cannot be an update.
set -euo pipefail
cd "$(dirname "$0")/.."

export EXPO_NO_TELEMETRY=1 CI=1
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Android/Sdk}"

signing="${PHONE_SIGNING:-$(cd "$(git rev-parse --git-common-dir)/.." && pwd)/.superpowers/phone-signing}"
if [ ! -f "$signing/hrun-live-voz.jks" ]; then
  mkdir -p "$signing"
  chmod 700 "$signing"
  echo '*' > "$signing/.gitignore"
  (umask 077 && openssl rand -hex 24 > "$signing/password")
  keytool -genkeypair -keystore "$signing/hrun-live-voz.jks" -storetype PKCS12 -storepass:file "$signing/password" \
    -alias voz -keyalg RSA -keysize 4096 -validity 20000 -dname "CN=HRun Live"
  chmod 600 "$signing/hrun-live-voz.jks"
fi

# Clean: the name, the id and the address are written into the project here, and a test build leaves its own.
npx expo prebuild --platform android --no-install --clean

# Android 11 as the oldest spares the native part the branches for phones nobody will use it on.
# arm64 is every phone of the last years. Not minified: a smaller APK is not worth a crash that only
# happens in the release build. Legacy packaging unpacks the native libraries when it is installed:
# without it, React Native does not find them in an emulator that translates arm64, and this way the APK
# that is tried there is the same one that goes to the phone.
nice -n 10 ./android/gradlew -p android :race:testReleaseUnitTest :app:assembleRelease \
  --max-workers=3 --console=plain \
  -Pandroid.minSdkVersion=30 \
  -PreactNativeArchitectures=arm64-v8a \
  -Pandroid.enableMinifyInReleaseBuilds=false \
  -Pexpo.useLegacyPackaging=true

# Gradle signs with the template's throwaway key. The real one goes on here, with its password read from the file.
tools=$(ls -d "$ANDROID_HOME"/build-tools/* | sort -V | tail -1)
mkdir -p dist
apk="dist/hrun-live-voz${PHONE_TEST_URL:+-prueba}.apk"
"$tools/apksigner" sign --ks "$signing/hrun-live-voz.jks" --ks-key-alias voz --ks-pass "file:$signing/password" \
  --out "$apk" android/app/build/outputs/apk/release/app-release.apk
"$tools/apksigner" verify --print-certs "$apk" | grep -m1 'SHA-256'
ls -l "$apk"
