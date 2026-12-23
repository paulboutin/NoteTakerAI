#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build/mobile-check"
xcodebuild -project NoteTakerAI.xcodeproj -scheme NoteTakerPhone \
    -configuration Release -destination 'generic/platform=iOS Simulator' \
    -derivedDataPath "$out" CODE_SIGNING_ALLOWED=NO build
phone="$out/Build/Products/Release-iphonesimulator/NoteTakerPhone.app"
watch="$phone/Watch/NoteTakerWatch.app"
test -x "$phone/NoteTakerPhone" && test -x "$watch/NoteTakerWatch" || exit 1
test "$(plutil -extract WKCompanionAppBundleIdentifier raw "$watch/Info.plist")" = \
     "$(plutil -extract CFBundleIdentifier raw "$phone/Info.plist")"
echo "Verified iPhone build and embedded watchOS app"
