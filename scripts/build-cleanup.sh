#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
revision=ec7f3ac9ab33e46b136eb5ab6a76c4d81f57c7f1
model_revision=9217f5db79a29953eb74d5343926648285ec7e67
model=models/qwen2.5-0.5b-instruct-q4_k_m.gguf
model_sha=74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db
mkdir -p vendor models .build
if [ ! -d vendor/llama.cpp/.git ]; then
    git clone --depth 1 --branch b4514 https://github.com/ggml-org/llama.cpp.git vendor/llama.cpp
fi
if [ "$(git -C vendor/llama.cpp rev-parse HEAD)" != "$revision" ]; then
    echo "Unexpected llama.cpp revision; restore the pinned b4514 checkout." >&2
    exit 1
fi
if [ ! -f "$model" ]; then
    curl -fL --retry 3 --connect-timeout 20 \
        "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/$model_revision/qwen2.5-0.5b-instruct-q4_k_m.gguf" -o "$model.part"
    echo "$model_sha  $model.part" | shasum -a 256 -c -
    mv "$model.part" "$model"
fi
echo "$model_sha  $model" | shasum -a 256 -c -
if [ ! -f models/QWEN-LICENSE.txt ]; then
    curl -fL --retry 3 --connect-timeout 20 \
        "https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF/resolve/$model_revision/LICENSE" -o models/QWEN-LICENSE.txt.part
    mv models/QWEN-LICENSE.txt.part models/QWEN-LICENSE.txt
fi
cmake_bin="$(command -v cmake || true)"
if [ -z "$cmake_bin" ]; then cmake_bin="$PWD/.tools/python/cmake/data/bin/cmake"; fi
"$cmake_bin" -S Native/CleanupCMake -B .build/cleanup-native -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DGGML_NATIVE=OFF \
    -DBUILD_SHARED_LIBS=OFF -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_TESTS=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=OFF -DGGML_METAL=OFF \
    -DGGML_OPENMP=OFF -DGGML_BLAS=OFF -DGGML_ACCELERATE=OFF -DGGML_LLAMAFILE=OFF
nice -n 10 "$cmake_bin" --build .build/cleanup-native --target dictation-cleanup -j 2
if [ -n "${1:-}" ]; then cp .build/cleanup-native/dictation-cleanup "$1"; fi
