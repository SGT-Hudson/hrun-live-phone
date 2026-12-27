#!/usr/bin/env bash
# Compiles ios/Speaker.swift on Linux against stand-ins for AVFoundation (ios-tests/stand-ins/) and runs
# what each voice variant has to do (ios-tests/speaker/main.swift). Any Swift 6 compiler for Linux.
# Not for a Mac: there the real AVFoundation is the check.
set -euo pipefail
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

swiftc -swift-version 5 -parse-as-library -emit-library -static -emit-module -module-name AVFoundation \
  -emit-module-path "$out/AVFoundation.swiftmodule" -o "$out/libAVFoundation.a" \
  ios-tests/stand-ins/AVFoundation.swift
# The app's pod is Swift 5 (Race.podspec), so these are too.
swiftc -swift-version 5 -I "$out" -L "$out" -lAVFoundation \
  ios/Speaker.swift ios/CheerSounds.swift ios/RaceRules.swift ios-tests/speaker/main.swift \
  -o "$out/speaker"
"$out/speaker"
