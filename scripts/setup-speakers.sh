#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p vendor/sherpa/include/sherpa-onnx/c-api models/diarization .build/downloads

fetch() {
    local url="$1" file="$2" sha="$3"
    if [ ! -f "$file" ]; then
        curl -fL --retry 3 --connect-timeout 20 "$url" -o "$file.part"
        mv "$file.part" "$file"
    fi
    echo "$sha  $file" | shasum -a 256 -c -
}

fetch https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.1/sherpa-onnx-v2.0.1-osx-universal2-shared-no-tts-lib.tar.bz2 \
    .build/downloads/sherpa.tar.bz2 242b0593a033456e9344a76a11713d1c55da794d0e37eabf6acabaf7beeb2b36
tar -xjf .build/downloads/sherpa.tar.bz2 -C vendor/sherpa --strip-components=1
curl -fsSL --retry 3 https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.1/sherpa-onnx/c-api/c-api.h \
    -o vendor/sherpa/include/sherpa-onnx/c-api/c-api.h
curl -fsSL --retry 3 https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.1/LICENSE -o vendor/sherpa/LICENSE
curl -fsSL --retry 3 https://raw.githubusercontent.com/microsoft/onnxruntime/v1.24.4/LICENSE -o vendor/sherpa/ONNX-RUNTIME-LICENSE

fetch https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2 \
    .build/downloads/segmentation.tar.bz2 24615ee884c897d9d2ba09bb4d30da6bb1b15e685065962db5b02e76e4996488
tar -xjf .build/downloads/segmentation.tar.bz2 -C models/diarization --strip-components=1
# The release asset was replaced on 2026-12-07. Keep existing verified installations usable.
embedding=models/diarization/wespeaker_en_voxceleb_resnet34_LM.onnx
previous_sha=e9848563da86f263117134dfd7ad63c92355b37de492b55e325400c9d9c39012
if [ ! -f "$embedding" ] || ! echo "$previous_sha  $embedding" | shasum -a 256 -c - >/dev/null 2>&1; then
    fetch https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/wespeaker_en_voxceleb_resnet34_LM.onnx \
        "$embedding" ce2c5db3fb2c438f1d58de35577c951bc27ea0d41ef74968de4a480a1a59e39b
fi
curl -fsSL --retry 3 https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34-LM/raw/main/README.md \
    -o models/diarization/WESPEAKER-MODEL-CARD.md
curl -fsSL --retry 3 https://creativecommons.org/licenses/by/4.0/legalcode.txt -o models/diarization/WESPEAKER-LICENSE.txt

