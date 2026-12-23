#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
arch=$1
cmake_bin="$(command -v cmake || true)"
if [ -z "$cmake_bin" ]; then cmake_bin="$PWD/.tools/python/cmake/data/bin/cmake"; fi
out=".build/release-native/$arch"
flags="-ffile-prefix-map=$PWD=. -ffile-prefix-map=$HOME=."
common=(-DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DCMAKE_OSX_ARCHITECTURES="$arch"
    -DCMAKE_SYSTEM_NAME=Darwin -DCMAKE_SYSTEM_PROCESSOR="$arch"
    -DCMAKE_C_FLAGS="$flags" -DCMAKE_CXX_FLAGS="$flags" -DBUILD_SHARED_LIBS=OFF
    -DGGML_NATIVE=OFF -DGGML_METAL=OFF -DGGML_OPENMP=OFF -DGGML_BLAS=OFF
    -DGGML_AVX=OFF -DGGML_AVX2=OFF -DGGML_F16C=OFF -DGGML_FMA=OFF -DGGML_BMI2=OFF -DGGML_SSE42=OFF)
"$cmake_bin" -S vendor/whisper.cpp -B "$out/whisper" "${common[@]}" -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=ON
"$cmake_bin" --build "$out/whisper" --target whisper-cli -j 3
"$cmake_bin" -S Native/CleanupCMake -B "$out/cleanup" "${common[@]}" -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF -DGGML_ACCELERATE=OFF -DGGML_LLAMAFILE=OFF
"$cmake_bin" --build "$out/cleanup" --target dictation-cleanup -j 3
