#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build/release"
app="$out/NoteTakerAI.app"
codesign --verify --deep --strict "$app"
bash scripts/check-deployment.sh "$app"
for file in "$app"/Contents/{MacOS/NoteTakerAI,Resources/{dictation-engine,dictation-cleanup,speaker-detector,whisper-cli},Frameworks/*.dylib}; do
    architectures=$(xcrun lipo -archs "$file")
    for required in arm64 x86_64; do
        if [[ " $architectures " != *" $required "* ]]; then
            echo "Missing $required in $file" >&2
            exit 1
        fi
    done
done
cmp LICENSE "$app/Contents/Resources/NoteTakerAI-LICENSE.txt"
cmp THIRD_PARTY.md "$app/Contents/Resources/THIRD_PARTY.md"
stage=$(mktemp -d "$PWD/.build/package.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/image"
ditto --norsrc --noextattr --noacl "$app" "$stage/image/NoteTakerAI.app"
codesign --verify --deep --strict "$stage/image/NoteTakerAI.app"
ln -s /Applications "$stage/image/Applications"
hdiutil create -volname NoteTakerAI -fs HFS+ -format UDZO -srcfolder "$stage/image" "$stage/NoteTakerAI.dmg"
hdiutil verify "$stage/NoteTakerAI.dmg"
(cd "$stage" && shasum -a 256 NoteTakerAI.dmg > NoteTakerAI.dmg.sha256)
mv "$stage/NoteTakerAI.dmg" "$stage/NoteTakerAI.dmg.sha256" "$out/"
(cd "$out" && shasum -a 256 -c NoteTakerAI.dmg.sha256)
