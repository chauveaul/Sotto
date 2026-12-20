#!/usr/bin/env bash
# Fetches what the macOS app needs into macos/Sotto/Vendor:
#   - sherpa-onnx's universal (arm64 + x86_64) shared libraries and C header
#   - the Silero VAD v5 model
#   - the bundled Moonshine v2 Tiny EN speech model
# Same pinned versions as scripts/fetch-deps.sh for Android.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VENDOR="$ROOT/macos/Sotto/Vendor"

SHERPA_VERSION="2.0.3"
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
  echo "Downloading silero_vad_v5.onnx..."
  curl -fL "${SHERPA_BASE}/asr-models/silero_vad_v5.onnx" -o "$VENDOR/models/silero_vad_v5.onnx"
fi

if [ ! -d "$VENDOR/models/${MOONSHINE}" ]; then
  echo "Downloading ${MOONSHINE}..."
  curl -fL "${SHERPA_BASE}/asr-models/${MOONSHINE}.tar.bz2" -o "$tmp/moonshine.tar.bz2"
  tar -xjf "$tmp/moonshine.tar.bz2" -C "$VENDOR/models"
  rm -rf "$VENDOR/models/${MOONSHINE}/test_wavs"
fi

echo "macOS dependencies ready in $VENDOR"
