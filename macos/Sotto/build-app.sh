#!/bin/sh
# Build Sotto.app (universal arm64 + x86_64, ad-hoc signed).
#
#   scripts/fetch-macos-deps.sh         # once, from the repository root
#   macos/Sotto/build-app.sh            # -> macos/Sotto/build/Sotto.app
#   macos/Sotto/build-app.sh --install  # also copies it to ~/Applications
#
# Set SOTTO_SIGN_IDENTITY to a code signing identity (for example a local
# self-signed certificate, as vibe-rpc's `notch sign` makes) to keep macOS's
# Microphone and Accessibility permissions across rebuilds; an ad-hoc
# signature changes with every build, so macOS asks again each time.
set -eu

cd "$(dirname "$0")"
VERSION="${SOTTO_VERSION:-$(grep -o 'versionName = "[^"]*"' ../../app/build.gradle.kts | cut -d'"' -f2)}"
APP="build/Sotto.app"
VENDOR="Vendor"
IDENTITY="${SOTTO_SIGN_IDENTITY:--}"

if [ ! -f "$VENDOR/sherpa-onnx/lib/libsherpa-onnx-c-api.dylib" ]; then
  echo "Missing $VENDOR/sherpa-onnx. Run scripts/fetch-macos-deps.sh first." >&2
  exit 1
fi

echo "Building Sotto ${VERSION}…"
swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Sotto"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/models" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Sotto"
cp "$VENDOR/sherpa-onnx/lib/libsherpa-onnx-c-api.dylib" "$VENDOR/sherpa-onnx/lib/libonnxruntime.dylib" "$APP/Contents/Frameworks/"
cp -R "$VENDOR/models/." "$APP/Contents/Resources/models/"

# App icon from the Android store icon, when the macOS tools are there.
ICON_SRC="../../fastlane/metadata/android/en-US/images/icon.png"
ICON_KEY=""
if [ -f "$ICON_SRC" ] && command -v iconutil >/dev/null 2>&1; then
  ICONSET="build/Sotto.iconset"
  rm -rf "$ICONSET" && mkdir -p "$ICONSET"
  for s in 16 32 128 256; do
    sips -z $s $s "$ICON_SRC" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) "$ICON_SRC" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
  done
  sips -z 512 512 "$ICON_SRC" --out "$ICONSET/icon_512x512.png" >/dev/null
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Sotto.icns" && ICON_KEY="<key>CFBundleIconFile</key><string>Sotto</string>"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Sotto</string>
  <key>CFBundleDisplayName</key><string>Sotto</string>
  <key>CFBundleIdentifier</key><string>dev.chauveau.sotto</string>
  <key>CFBundleExecutable</key><string>Sotto</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <!-- No Dock icon or app menu: Sotto lives in the notch only. -->
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <!-- Required: macOS shows this when asking for the microphone, and kills an app that records without it. -->
  <key>NSMicrophoneUsageDescription</key><string>Sotto turns your speech into text on this Mac. Audio never leaves your computer.</string>
  ${ICON_KEY}
</dict>
</plist>
PLIST

# Sign the libraries first, then the app around them.
for lib in "$APP"/Contents/Frameworks/*.dylib; do
  codesign --force --sign "$IDENTITY" "$lib" >/dev/null
done
codesign --force --sign "$IDENTITY" "$APP" >/dev/null
codesign --verify --strict "$APP"
echo "Built $(pwd)/$APP"

if [ "${1:-}" = "--install" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Sotto.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "Installed to ~/Applications/Sotto.app. Open it, then hover the notch or press ⌃⌥D."
fi
