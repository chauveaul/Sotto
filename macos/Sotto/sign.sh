#!/usr/bin/env bash
# Self-sign Sotto.app with a persistent local Code Signing certificate in the
# login keychain so macOS preserves Microphone and Accessibility permissions
# across rebuilds and updates.
#
# Usage:
#   macos/Sotto/sign.sh                     # create cert if needed & sign installed/built Sotto.app
#   macos/Sotto/sign.sh path/to/Sotto.app   # sign a specific Sotto.app bundle
#   macos/Sotto/sign.sh setup               # create & trust "Sotto Local Signing" cert only
#   macos/Sotto/sign.sh status              # show cert & current Sotto.app signature status
#   macos/Sotto/sign.sh remove              # delete "Sotto Local Signing" from login keychain
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IDENTITY="${SOTTO_SIGN_IDENTITY:-Sotto Local Signing}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"
ENTITLEMENTS="${SCRIPT_DIR}/Sotto.entitlements"
OPENSSL="/usr/bin/openssl"

has_identity() {
  security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -Fq "\"${IDENTITY}\""
}

TMP_DIR=""
cleanup_tmp() {
  if [ -n "${TMP_DIR}" ] && [ -d "${TMP_DIR}" ]; then
    rm -rf "${TMP_DIR}"
  fi
}
trap cleanup_tmp EXIT

setup_cert() {
  if has_identity; then
    echo "Code signing identity \"${IDENTITY}\" is already installed and trusted."
    return 0
  fi

  echo "Creating local code signing certificate \"${IDENTITY}\"..."
  TMP_DIR="$(mktemp -d)"

  local cfg="$TMP_DIR/cert.cnf"
  local key="$TMP_DIR/key.pem"
  local crt="$TMP_DIR/cert.pem"
  local p12="$TMP_DIR/cert.p12"
  local pass
  pass="$("$OPENSSL" rand -hex 16)"

  cat > "$cfg" <<EOF
[req]
distinguished_name = dn
x509_extensions = codesign_ext
prompt = no

[dn]
CN = ${IDENTITY}
O = Sotto Local

[codesign_ext]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

  "$OPENSSL" req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
    -keyout "$key" -out "$crt" -config "$cfg" 2>/dev/null

  "$OPENSSL" pkcs12 -export -inkey "$key" -in "$crt" -out "$p12" \
    -passout "pass:${pass}" -name "$IDENTITY"

  # Import into login keychain and allow codesign to access the private key.
  security import "$p12" -k "$KEYCHAIN" -P "$pass" \
    -T /usr/bin/codesign -T /usr/bin/security >/dev/null

  # Trust the self-signed leaf certificate for code signing (macOS may prompt for your login password).
  echo "Trusting \"${IDENTITY}\" for code signing in login keychain (macOS may ask for your password)..."
  security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$crt"

  if has_identity; then
    echo "Ready: \"${IDENTITY}\" is now trusted for code signing."
  else
    echo "Certificate imported, but not yet shown as valid by security find-identity." >&2
    echo "Open Keychain Access -> login -> \"${IDENTITY}\" -> Trust -> Code Signing -> Always Trust." >&2
    return 1
  fi
}

sign_app() {
  local app="$1"
  if [ ! -d "$app" ]; then
    echo "App bundle not found: $app" >&2
    exit 1
  fi
  setup_cert

  echo "Signing ${app} with \"${IDENTITY}\"..."
  if [ -d "$app/Contents/Frameworks" ]; then
    for lib in "$app"/Contents/Frameworks/*.dylib; do
      [ -e "$lib" ] || continue
      codesign --force --sign "$IDENTITY" "$lib"
    done
  fi
  if [ -f "$ENTITLEMENTS" ]; then
    codesign --force --entitlements "$ENTITLEMENTS" --sign "$IDENTITY" "$app"
  else
    codesign --force --sign "$IDENTITY" "$app"
  fi
  codesign --verify --deep --strict "$app"
  echo "Verified signature for ${app}:"
  codesign -dv --verbose=2 "$app" 2>&1 | grep -E '^(Identifier|Authority|CDHash|Signature)=' || true
}

show_status() {
  if has_identity; then
    echo "Certificate: \"${IDENTITY}\" (valid & trusted)"
    security find-identity -v -p codesigning "$KEYCHAIN" | grep -F "\"${IDENTITY}\"" || true
  else
    echo "Certificate: \"${IDENTITY}\" not installed (run macos/Sotto/sign.sh setup)"
  fi

  for candidate in "$HOME/Applications/Sotto.app" "$SCRIPT_DIR/build/Sotto.app"; do
    if [ -d "$candidate" ]; then
      echo ""
      echo "Bundle: ${candidate}"
      codesign -dv --verbose=2 "$candidate" 2>&1 | grep -E '^(Identifier|Authority|Signature)=' || true
    fi
  done
}

remove_cert() {
  echo "Removing \"${IDENTITY}\" from login keychain..."
  security delete-certificate -c "$IDENTITY" -t "$KEYCHAIN" 2>/dev/null || true
  security delete-identity -c "$IDENTITY" "$KEYCHAIN" 2>/dev/null || true
  echo "Removed \"${IDENTITY}\" (if present)."
}

cmd="${1:-}"
case "$cmd" in
  setup|--setup)
    setup_cert
    ;;
  status|--status)
    show_status
    ;;
  remove|--remove)
    remove_cert
    ;;
  -h|--help)
    sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'
    ;;
  "")
    if [ -d "$HOME/Applications/Sotto.app" ]; then
      sign_app "$HOME/Applications/Sotto.app"
    elif [ -d "$SCRIPT_DIR/build/Sotto.app" ]; then
      sign_app "$SCRIPT_DIR/build/Sotto.app"
    else
      echo "No Sotto.app found in ~/Applications or macos/Sotto/build. Run build-app.sh first, or run sign.sh setup." >&2
      exit 1
    fi
    ;;
  *)
    sign_app "$cmd"
    ;;
esac
