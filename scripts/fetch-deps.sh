#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SHERPA_VERSION="2.0.3"
# Also in scripts/fetch-macos-deps.sh and nix/llama.nix. CI checks that they match.
LLAMA_COMMIT="66f43d51f11f5e5300e3195a4e96add8fd359e2e"
SHERPA_BASE="https://github.com/k2-fsa/sherpa-onnx/releases/download"

mkdir -p libs app/src/main/assets/models third_party

if [ ! -f "libs/sherpa-onnx-${SHERPA_VERSION}.aar" ]; then
  echo "Downloading sherpa-onnx-${SHERPA_VERSION}.aar..."
  curl -fL "${SHERPA_BASE}/v${SHERPA_VERSION}/sherpa-onnx-${SHERPA_VERSION}.aar" \
    -o "libs/sherpa-onnx-${SHERPA_VERSION}.aar"
fi

if [ ! -f "app/src/main/assets/models/silero_vad_v5.onnx" ]; then
  echo "Downloading silero_vad_v5.onnx..."
  curl -fL "${SHERPA_BASE}/asr-models/silero_vad_v5.onnx" \
    -o "app/src/main/assets/models/silero_vad_v5.onnx"
fi

if [ ! -d "app/src/main/assets/models/sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27" ]; then
  echo "Downloading sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27..."
  tmp="$(mktemp -d)"
  trap 'rm -rf "$tmp"' EXIT
  curl -fL "${SHERPA_BASE}/asr-models/sherpa-onnx-moonshine-tiny-en-quantized-2026-02-27.tar.bz2" \
    -o "$tmp/moonshine.tar.bz2"
  tar -xjf "$tmp/moonshine.tar.bz2" -C app/src/main/assets/models
fi

if [ ! -d "third_party/llama.cpp" ]; then
  echo "Fetching llama.cpp..."
  # A single pinned commit. `git clone` can't check one out directly.
  git init -q "third_party/llama.cpp"
  git -C "third_party/llama.cpp" fetch -q --depth 1 https://github.com/ggml-org/llama.cpp.git "$LLAMA_COMMIT"
  git -C "third_party/llama.cpp" checkout -q FETCH_HEAD
fi

echo "All dependencies ready."
