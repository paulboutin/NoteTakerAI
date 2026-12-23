#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
output="${1:-.build/dictation-engine}"
mkdir -p "$(dirname "$output")"
xcrun clang++ -mmacosx-version-min=15.0 -O2 -std=c++17 -I vendor/whisper.cpp/include -I vendor/whisper.cpp/ggml/include \
    Native/DictationEngine.cpp .build/whisper/src/libwhisper.a .build/whisper/ggml/src/libggml.a \
    .build/whisper/ggml/src/libggml-cpu.a .build/whisper/ggml/src/libggml-base.a \
    -framework Accelerate -lm -o "$output"
