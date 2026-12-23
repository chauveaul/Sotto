#!/usr/bin/env bash
# Android, macOS and NixOS have to build the same llama.cpp commit.
set -euo pipefail
cd "$(dirname "$0")/.."

files=(scripts/fetch-deps.sh scripts/fetch-macos-deps.sh nix/llama.nix)
pins=()
for file in "${files[@]}"; do
  pin=$(grep -oE '\b[0-9a-f]{40}\b' "$file" | sort -u)
  if [ "$(wc -w <<<"$pin")" -ne 1 ]; then
    echo "$file: expected one llama.cpp commit, found: ${pin:-none}" >&2
    exit 1
  fi
  echo "$pin  $file"
  pins+=("$pin")
done
if [ "$(printf '%s\n' "${pins[@]}" | sort -u | wc -l)" -ne 1 ]; then
  echo "The llama.cpp commits differ." >&2
  exit 1
fi
