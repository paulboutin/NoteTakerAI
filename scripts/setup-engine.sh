#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

revision=d1be6fde11ac6e0407606b4e42fe72d34add8037
model_sha=4baf70dd0d7c4247ba2b81fafd9c01005ac77c2f9ef064e00dcf195d0e2fdd2f
mkdir -p vendor models .tools .build
if [ ! -d vendor/whisper.cpp/.git ]; then
    git clone --depth 1 --branch v1.9.5 https://github.com/ggml-org/whisper.cpp.git vendor/whisper.cpp
fi
if [ "$(git -C vendor/whisper.cpp rev-parse HEAD)" != "$revision" ]; then
    echo "Unexpected whisper.cpp revision. Restore the pinned v1.9.5 checkout before building." >&2
    exit 1
fi

if command -v cmake >/dev/null 2>&1; then
    cmake_bin="$(command -v cmake)"
else
    cmake_bin="$PWD/.tools/python/cmake/data/bin/cmake"
    if [ ! -x "$cmake_bin" ]; then
        python3 -m pip install --target .tools/python 'cmake==3.31.6'
    fi
fi
"$cmake_bin" -S vendor/whisper.cpp -B .build/whisper -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DGGML_NATIVE=OFF \
    -DBUILD_SHARED_LIBS=OFF -DGGML_METAL=OFF -DGGML_OPENMP=OFF -DGGML_BLAS=OFF \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=ON
nice -n 10 "$cmake_bin" --build .build/whisper --target whisper-cli -j 2

model=models/ggml-base.en-q5_1.bin
if [ ! -f "$model" ]; then
    curl -fL --retry 3 --connect-timeout 20 \
        https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en-q5_1.bin -o "$model.part"
    mv "$model.part" "$model"
fi
echo "$model_sha  $model" | shasum -a 256 -c -

