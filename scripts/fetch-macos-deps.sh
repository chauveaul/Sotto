#!/usr/bin/env bash
# Fetches and builds what the macOS app needs into macos/Sotto/Vendor:
#   - sherpa-onnx's universal (arm64 + x86_64) shared libraries and C header
#   - the Silero VAD v5 model
#   - the bundled Moonshine v2 Tiny EN speech model
#   - libsotto_llama.dylib (universal arm64 + x86_64) from third_party/llama.cpp
# Same pinned versions as scripts/fetch-deps.sh for Android.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR="$ROOT/macos/Sotto/Vendor"
ANDROID_MODELS="$ROOT/app/src/main/assets/models"

SHERPA_VERSION="2.0.3"
# Also in scripts/fetch-deps.sh and nix/llama.nix. CI checks that they match.
LLAMA_COMMIT="66f43d51f11f5e5300e3195a4e96add8fd359e2e"
SHERPA_BASE="https://github.com/k2-fsa/sherpa-onnx/releases/download"
SHERPA_PKG="sherpa-onnx-v${SHERPA_VERSION}-osx-universal2-shared"
MOONSHINE="sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27"

mkdir -p "$VENDOR/models"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

if [ ! -f "$VENDOR/sherpa-onnx/lib/libsherpa-onnx-c-api.dylib" ] || [ "$(cat "$VENDOR/sherpa-onnx/VERSION" 2>/dev/null)" != "$SHERPA_VERSION" ]; then
  echo "Downloading ${SHERPA_PKG}..."
  curl -fL "${SHERPA_BASE}/v${SHERPA_VERSION}/${SHERPA_PKG}.tar.bz2" -o "$tmp/sherpa.tar.bz2"
  tar -xjf "$tmp/sherpa.tar.bz2" -C "$tmp"
  rm -rf "$VENDOR/sherpa-onnx"
  mkdir -p "$VENDOR/sherpa-onnx/lib"
  cp -R "$tmp/${SHERPA_PKG}/include" "$VENDOR/sherpa-onnx/"
  cp "$tmp/${SHERPA_PKG}/lib/libsherpa-onnx-c-api.dylib" "$tmp/${SHERPA_PKG}/lib/libonnxruntime.dylib" "$VENDOR/sherpa-onnx/lib/"
  echo "$SHERPA_VERSION" > "$VENDOR/sherpa-onnx/VERSION"
fi

if [ ! -f "$VENDOR/models/silero_vad_v5.onnx" ]; then
  if [ -f "$ANDROID_MODELS/silero_vad_v5.onnx" ]; then
    echo "Copying silero_vad_v5.onnx from Android assets..."
    cp "$ANDROID_MODELS/silero_vad_v5.onnx" "$VENDOR/models/silero_vad_v5.onnx"
  else
    echo "Downloading silero_vad_v5.onnx..."
    curl -fL "${SHERPA_BASE}/asr-models/silero_vad_v5.onnx" -o "$VENDOR/models/silero_vad_v5.onnx"
  fi
fi

if [ ! -d "$VENDOR/models/${MOONSHINE}" ]; then
  if [ -d "$ANDROID_MODELS/${MOONSHINE}" ]; then
    echo "Copying ${MOONSHINE} from Android assets..."
    cp -R "$ANDROID_MODELS/${MOONSHINE}" "$VENDOR/models/${MOONSHINE}"
    rm -rf "$VENDOR/models/${MOONSHINE}/test_wavs"
  else
    echo "Downloading ${MOONSHINE}..."
    curl -fL "${SHERPA_BASE}/asr-models/${MOONSHINE}.tar.bz2" -o "$tmp/moonshine.tar.bz2"
    tar -xjf "$tmp/moonshine.tar.bz2" -C "$VENDOR/models"
    rm -rf "$VENDOR/models/${MOONSHINE}/test_wavs"
  fi
fi

if [ "${SOTTO_SKIP_LLAMA:-0}" != "1" ]; then
  if [ ! -d "$ROOT/third_party/llama.cpp" ]; then
    echo "Fetching llama.cpp..."
    # A single pinned commit. `git clone` can't check one out directly.
    git init -q "$ROOT/third_party/llama.cpp"
    git -C "$ROOT/third_party/llama.cpp" fetch -q --depth 1 https://github.com/ggml-org/llama.cpp.git "$LLAMA_COMMIT"
    git -C "$ROOT/third_party/llama.cpp" checkout -q FETCH_HEAD
  fi

  LLAMA_LIB="$VENDOR/llama/lib/libsotto_llama.dylib"
  if [ ! -f "$LLAMA_LIB" ]; then
    if command -v cmake >/dev/null 2>&1; then
      echo "Building universal libsotto_llama.dylib (arm64 + x86_64)..."
      LLAMA_BUILD="$tmp/llama-build"
      cmake -S "$ROOT/shared/Native" -B "$LLAMA_BUILD" \
        -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" \
        -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
      cmake --build "$LLAMA_BUILD" --target sotto_llama --parallel "$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"
      mkdir -p "$VENDOR/llama/lib"
      cp "$LLAMA_BUILD/libsotto_llama.dylib" "$LLAMA_LIB"
      install_name_tool -id "@rpath/libsotto_llama.dylib" "$LLAMA_LIB"
    else
      echo "Warning: cmake not found; skipping libsotto_llama.dylib (Smart LLM will be disabled)." >&2
    fi
  fi
fi

echo "macOS dependencies ready in $VENDOR"
