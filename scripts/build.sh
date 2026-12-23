#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if ! grep -q '^CMAKE_OSX_DEPLOYMENT_TARGET:STRING=15\.0$' .build/whisper/CMakeCache.txt 2>/dev/null ||
   ! grep -q '^GGML_NATIVE:BOOL=OFF$' .build/whisper/CMakeCache.txt 2>/dev/null ||
   [ ! -x .build/whisper/bin/whisper-cli ] || [ ! -f .build/whisper/src/libwhisper.a ] || [ ! -f models/ggml-base.en-q5_1.bin ]; then
    bash scripts/setup-engine.sh
fi
if [ ! -f vendor/sherpa/LICENSE ] || [ ! -f vendor/sherpa/lib/libonnxruntime.dylib ] || \
   [ ! -f vendor/sherpa/include/sherpa-onnx/c-api/c-api.h ] || [ ! -f models/diarization/model.int8.onnx ] || \
   [ ! -f models/diarization/wespeaker_en_voxceleb_resnet34_LM.onnx ] || [ ! -f models/diarization/WESPEAKER-LICENSE.txt ]; then
    bash scripts/setup-speakers.sh
fi

app="${1:-$PWD/.build/NoteTakerAI.app}"
python3 - "$app/Contents/MacOS/NoteTakerAI" <<'PY'
import subprocess, sys
from pathlib import Path
executable = str(Path(sys.argv[1]).resolve())
if executable in subprocess.check_output(['ps', '-axo', 'comm='], text=True).splitlines():
    sys.exit('Quit this app before rebuilding its bundle, or supply a separate staging path.')
PY
if [ ! -f Assets/AppIcon.icns ]; then bash scripts/generate-icon.sh; fi
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$app/Contents/Frameworks" .build/module-cache
cp LICENSE "$app/Contents/Resources/NoteTakerAI-LICENSE.txt"
cp Notices/Whisper-LICENSE.txt "$app/Contents/Resources/"
cp THIRD_PARTY.md "$app/Contents/Resources/THIRD_PARTY.md"
cp Assets/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
bash scripts/build-dictation.sh "$app/Contents/Resources/dictation-engine"
bash scripts/build-cleanup.sh "$app/Contents/Resources/dictation-cleanup"
xcrun clang++ -mmacosx-version-min=15.0 -O2 -std=c++17 -I vendor/sherpa/include Native/SpeakerDetector.cpp \
    -L vendor/sherpa/lib -lsherpa-onnx-c-api -Wl,-rpath,@executable_path/../Frameworks \
    -o "$app/Contents/Resources/speaker-detector"
cp vendor/sherpa/lib/libsherpa-onnx-c-api.dylib vendor/sherpa/lib/libonnxruntime.dylib "$app/Contents/Frameworks/"
xcrun swiftc -swift-version 5 -O -parse-as-library -module-cache-path "$PWD/.build/module-cache" \
    -target "$(uname -m)-apple-macosx15.0" Sources/*.swift -o "$app/Contents/MacOS/NoteTakerAI"
cp .build/whisper/bin/whisper-cli "$app/Contents/Resources/"
cp models/ggml-base.en-q5_1.bin "$app/Contents/Resources/"
cp models/qwen2.5-0.5b-instruct-q4_k_m.gguf models/QWEN-LICENSE.txt "$app/Contents/Resources/"
cp vendor/llama.cpp/LICENSE "$app/Contents/Resources/llama.cpp-LICENSE.txt"
cp models/diarization/model.int8.onnx "$app/Contents/Resources/segmentation.int8.onnx"
cp models/diarization/wespeaker_en_voxceleb_resnet34_LM.onnx "$app/Contents/Resources/speaker-embedding.onnx"
cp vendor/whisper.cpp/LICENSE "$app/Contents/Resources/whisper.cpp-LICENSE.txt"
cp vendor/sherpa/LICENSE "$app/Contents/Resources/sherpa-LICENSE.txt"
cp vendor/sherpa/ONNX-RUNTIME-LICENSE "$app/Contents/Resources/ONNX-RUNTIME-LICENSE.txt"
cp models/diarization/LICENSE "$app/Contents/Resources/pyannote-LICENSE.txt"
cp models/diarization/WESPEAKER-LICENSE.txt models/diarization/WESPEAKER-MODEL-CARD.md "$app/Contents/Resources/"
rm -f "$app/Contents/Resources/ggml-tiny.en-q5_1.bin"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.paulboutin.NoteTakerAI</string>
  <key>CFBundleName</key><string>NoteTakerAI</string>
  <key>CFBundleDisplayName</key><string>NoteTakerAI</string>
  <key>CFBundleExecutable</key><string>NoteTakerAI</string>
  <key>CFBundleIconFile</key><string>AppIcon.icns</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>21</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Receive your Apple Watch audio from the paired NoteTakerAI iPhone app.</string>
  <key>NSBonjourServices</key><array><string>_ntawatch._tcp</string></array>
  <key>NSMicrophoneUsageDescription</key><string>Record conversations or dictate into your selected app, only when you start capture. Audio stays on this Mac.</string>
  <key>NSSpeechRecognitionUsageDescription</key><string>Compare Apple Dictation with Whisper Base. Apple recognition is required to run on this Mac; the app never falls back to a server.</string>
  <key>NSAudioCaptureUsageDescription</key><string>Record audio playing on your Mac alongside your microphone, only when you choose Microphone + Mac audio.</string>
  <key>NSScreenCaptureUsageDescription</key><string>Capture Mac audio for your local recording. No screen video or screenshots are saved.</string>
</dict></plist>
PLIST
bash scripts/check-deployment.sh "$app"
codesign --force --sign - "$app/Contents/Resources/whisper-cli"
codesign --force --sign - "$app/Contents/Resources/dictation-engine"
codesign --force --sign - "$app/Contents/Resources/dictation-cleanup"
codesign --force --sign - "$app/Contents/Frameworks/libonnxruntime.dylib"
codesign --force --sign - "$app/Contents/Frameworks/libsherpa-onnx-c-api.dylib"
codesign --force --sign - "$app/Contents/Resources/speaker-detector"
codesign --force --sign - "$app"
touch "$app"
registrar=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [ "$app" = "$PWD/.build/NoteTakerAI.app" ] && [ -x "$registrar" ]; then "$registrar" -f "$app"; fi
echo "Built: $app"

