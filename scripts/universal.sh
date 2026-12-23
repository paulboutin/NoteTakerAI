#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Always stage separately. Never modify the development app or an open release.
mkdir -p .build/release
stage=$(mktemp -d "$PWD/.build/universal.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/NoteTakerAI.app"
bash scripts/build.sh "$app"
for arch in arm64 x86_64; do
    bash scripts/release-engines.sh "$arch"
    out=".build/release-native/$arch"
    whisper="$out/whisper"
    flags=(-arch "$arch" -mmacosx-version-min=15.0 -O2 -std=c++17 "-ffile-prefix-map=$PWD=.")
    xcrun clang++ "${flags[@]}" -I vendor/whisper.cpp/include -I vendor/whisper.cpp/ggml/include \
        Native/DictationEngine.cpp "$whisper/src/libwhisper.a" "$whisper/ggml/src/"{libggml,libggml-cpu,libggml-base}.a \
        -framework Accelerate -lm -o "$out/dictation-engine"
    xcrun clang++ "${flags[@]}" -I vendor/sherpa/include Native/SpeakerDetector.cpp \
        -L vendor/sherpa/lib -lsherpa-onnx-c-api -Wl,-rpath,@executable_path/../Frameworks -o "$out/speaker-detector"
    cp "$out/cleanup/dictation-cleanup" "$out/"
    cp "$whisper/bin/whisper-cli" "$out/"
    if [[ "$arch" = "$(uname -m)" ]]; then
        cp "$app/Contents/MacOS/NoteTakerAI" "$out/"
    else
        xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path "$PWD/.build/module-cache" \
            -target "$arch-apple-macosx15.0" Sources/*.swift -o "$out/NoteTakerAI"
    fi
done
for binary in Resources/{dictation-engine,dictation-cleanup,speaker-detector,whisper-cli} MacOS/NoteTakerAI; do
    name=${binary##*/}
    file="$app/Contents/$binary"
    xcrun lipo -create ".build/release-native/arm64/$name" ".build/release-native/x86_64/$name" -output "$file"
    if LC_ALL=C grep -aFq '/Users/' "$file"; then echo "Build path in $binary" >&2; exit 1; fi
    if [[ "$binary" = Resources/* ]]; then codesign --force --sign - "$file"; fi
done
codesign --force --sign - "$app"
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
target="$PWD/.build/release/NoteTakerAI.app"
if ps -axo comm= | grep -Fx "$target/Contents/MacOS/NoteTakerAI"; then echo 'Quit the release copy first.' >&2; exit 1; fi
if [[ -e "$target" ]]; then mv "$target" "$stage/previous.app"; fi
mv "$app" "$target"
echo "Universal app ready at $target"
