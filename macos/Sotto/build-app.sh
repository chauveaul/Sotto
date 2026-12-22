#!/bin/sh
# Build Sotto.app (universal arm64 + x86_64).
#
# Usage:
#   scripts/fetch-macos-deps.sh                     # once, from repository root
#   macos/Sotto/build-app.sh                        # -> macos/Sotto/build/Sotto.app
#   macos/Sotto/build-app.sh --self-sign --install  # create/use local cert & install to ~/Applications
#   macos/Sotto/build-app.sh --dmg                  # also builds a universal .dmg
#   macos/Sotto/build-app.sh --dmg --notarize       # Developer ID sign, notarize & staple
#
# Signing:
#   - If SOTTO_SIGN_IDENTITY is set, uses that identity.
#   - Else if --self-sign is passed, runs ./sign.sh setup and signs with "Sotto Local Signing".
#   - Else if "Sotto Local Signing" already exists in your login keychain (non-CI), uses it automatically.
#   - Otherwise falls back to ad-hoc ("-").
#   When signing with a "Developer ID Application: ..." certificate, Hardened Runtime +
#   secure timestamp + Sotto.entitlements are enabled automatically.
#
# Notarization (with --notarize):
#   Provide either NOTARY_KEYCHAIN_PROFILE, or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_PASSWORD.
set -eu

cd "$(dirname "$0")"
VERSION="${SOTTO_VERSION:-$(grep -o 'versionName = "[^"]*"' ../../app/build.gradle.kts | cut -d'"' -f2)}"
APP="build/Sotto.app"
VENDOR="Vendor"
ENTITLEMENTS="$(pwd)/Sotto.entitlements"
DEFAULT_LOCAL_IDENTITY="Sotto Local Signing"

DO_INSTALL=0
DO_DMG=0
DO_NOTARIZE=0
DO_SELF_SIGN=0
for arg in "$@"; do
  case "$arg" in
    --install) DO_INSTALL=1 ;;
    --dmg) DO_DMG=1 ;;
    --notarize) DO_NOTARIZE=1 ;;
    --self-sign) DO_SELF_SIGN=1 ;;
    *) echo "Unknown argument: $arg" >&2; exit 2 ;;
  esac
done

if [ -n "${SOTTO_SIGN_IDENTITY:-}" ]; then
  IDENTITY="$SOTTO_SIGN_IDENTITY"
elif [ "$DO_SELF_SIGN" -eq 1 ]; then
  ./sign.sh setup
  IDENTITY="$DEFAULT_LOCAL_IDENTITY"
elif [ "${CI:-}" != "true" ] && security find-identity -v -p codesigning "${HOME}/Library/Keychains/login.keychain-db" 2>/dev/null | grep -Fq "\"${DEFAULT_LOCAL_IDENTITY}\""; then
  IDENTITY="$DEFAULT_LOCAL_IDENTITY"
else
  IDENTITY="-"
fi

if [ ! -f "$VENDOR/sherpa-onnx/lib/libsherpa-onnx-c-api.dylib" ]; then
  echo "Missing $VENDOR/sherpa-onnx. Run scripts/fetch-macos-deps.sh first." >&2
  exit 1
fi

echo "Building Sotto ${VERSION} (universal arm64 + x86_64)…"
# shellcheck disable=SC2086
swift build -c release --arch arm64 --arch x86_64 ${SWIFT_BUILD_FLAGS:-}
# shellcheck disable=SC2086
BIN="$(swift build -c release --arch arm64 --arch x86_64 ${SWIFT_BUILD_FLAGS:-} --show-bin-path)/Sotto"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/models" "$APP/Contents/Frameworks"
cp "$BIN" "$APP/Contents/MacOS/Sotto"
cp "$VENDOR/sherpa-onnx/lib/libsherpa-onnx-c-api.dylib" "$VENDOR/sherpa-onnx/lib/libonnxruntime.dylib" "$APP/Contents/Frameworks/"
if [ -f "$VENDOR/llama/lib/libsotto_llama.dylib" ]; then
  cp "$VENDOR/llama/lib/libsotto_llama.dylib" "$APP/Contents/Frameworks/"
fi
cp -R "$VENDOR/models/." "$APP/Contents/Resources/models/"

# App icon from the Android store icon (iconutil with sips fallback).
ICON_SRC="../../fastlane/metadata/android/en-US/images/icon.png"
ICON_KEY=""
if [ -f "$ICON_SRC" ]; then
  ICONSET="build/Sotto.iconset"
  rm -rf "$ICONSET" && mkdir -p "$ICONSET"
  for s in 16 32 128 256 512; do
    sips -s format png -z $s $s "$ICON_SRC" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null 2>&1 || true
    sips -s format png -z $((s * 2)) $((s * 2)) "$ICON_SRC" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null 2>&1 || true
  done
  if command -v iconutil >/dev/null 2>&1 && iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Sotto.icns" 2>/dev/null; then
    ICON_KEY="<key>CFBundleIconFile</key><string>Sotto</string>"
  elif sips -s format icns "$ICON_SRC" --out "$APP/Contents/Resources/Sotto.icns" >/dev/null 2>&1; then
    ICON_KEY="<key>CFBundleIconFile</key><string>Sotto</string>"
  fi
  rm -rf "$ICONSET"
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
  <!-- No Dock icon: Sotto lives in the notch and menu bar. -->
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <!-- Required: macOS shows this when asking for the microphone, and kills an app that records without it. -->
  <key>NSMicrophoneUsageDescription</key><string>Sotto turns your speech into text on this Mac. Audio never leaves your computer.</string>
  <!-- Offline voice-note / audio file transcription via Finder Open With -->
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key><string>Audio File</string>
      <key>CFBundleTypeRole</key><string>Viewer</string>
      <key>LSHandlerRank</key><string>Alternate</string>
      <key>LSItemContentTypes</key>
      <array>
        <string>public.audio</string>
        <string>public.mp3</string>
        <string>com.apple.m4a-audio</string>
        <string>com.microsoft.waveform-audio</string>
        <string>public.mpeg-4</string>
      </array>
    </dict>
  </array>
  ${ICON_KEY}
</dict>
</plist>
PLIST

# Sign embedded libraries first, then the app bundle.
SIGN_IS_DEVID=0
case "$IDENTITY" in
  "Developer ID Application:"*) SIGN_IS_DEVID=1 ;;
esac

echo "Signing Sotto.app with identity: ${IDENTITY}"
for lib in "$APP"/Contents/Frameworks/*.dylib; do
  if [ "$SIGN_IS_DEVID" -eq 1 ]; then
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$lib"
  else
    codesign --force --sign "$IDENTITY" "$lib" >/dev/null
  fi
done

if [ "$SIGN_IS_DEVID" -eq 1 ]; then
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP"
elif [ "$IDENTITY" != "-" ]; then
  codesign --force --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$APP" >/dev/null
else
  codesign --force --sign "$IDENTITY" "$APP" >/dev/null
fi

codesign --verify --deep --strict "$APP"
echo "Built $(pwd)/$APP"

notarize_artifact() {
  TARGET="$1"
  echo "Submitting $TARGET for Apple notarization…"
  if [ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]; then
    xcrun notarytool submit "$TARGET" --keychain-profile "$NOTARY_KEYCHAIN_PROFILE" --wait
  elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ]; then
    xcrun notarytool submit "$TARGET" \
      --apple-id "$APPLE_ID" \
      --team-id "$APPLE_TEAM_ID" \
      --password "$APPLE_APP_PASSWORD" \
      --wait
  else
    echo "Notarization requested but neither NOTARY_KEYCHAIN_PROFILE nor APPLE_ID/APPLE_TEAM_ID/APPLE_APP_PASSWORD is set." >&2
    exit 1
  fi
}

if [ "$DO_NOTARIZE" -eq 1 ] && [ "$DO_DMG" -eq 0 ]; then
  ZIP="build/Sotto-${VERSION}-macos-universal.zip"
  rm -f "$ZIP"
  ditto -c -k --keepParent "$APP" "$ZIP"
  notarize_artifact "$ZIP"
  xcrun stapler staple "$APP"
  xcrun stapler validate "$APP"
fi

if [ "$DO_DMG" -eq 1 ]; then
  DMG="build/Sotto-${VERSION}-macos-universal.dmg"
  STAGING="build/dmg-staging"
  rm -rf "$STAGING" "$DMG"
  mkdir -p "$STAGING"
  cp -R "$APP" "$STAGING/"
  ln -s /Applications "$STAGING/Applications"
  hdiutil create -volname "Sotto ${VERSION}" -srcfolder "$STAGING" -ov -format UDZO "$DMG" >/dev/null
  rm -rf "$STAGING"
  if [ "$SIGN_IS_DEVID" -eq 1 ]; then
    codesign --force --timestamp --sign "$IDENTITY" "$DMG"
  fi
  if [ "$DO_NOTARIZE" -eq 1 ]; then
    notarize_artifact "$DMG"
    xcrun stapler staple "$DMG"
    xcrun stapler validate "$DMG"
  fi
  echo "Built $(pwd)/$DMG"
fi

if [ "$DO_INSTALL" -eq 1 ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Sotto.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "Installed to ~/Applications/Sotto.app. Open it, then hover the notch, click the menu bar icon, or press ⌃⌥D."
fi
