#!/usr/bin/env bash
# Signs a built Kite.app (Chromium build) inside-out.
#
# Signing identity priority:
#   1. EMBARK_SIGNING_P12 (CI / exported identity in environment)
#   2. SIGNING_IDENTITY env var, or an installed "Developer ID Application" identity for team
#      4TK5PNR392 in the login keychain (Hardened Runtime + secure timestamp, ready for
#      notarization and zero Keychain re-prompts across updates).
#   3. Local self-signed fallback ("Embark Local Dev") for contributors without a Developer ID.
#
# Usage: scripts/sign-local.sh path/to/Kite.app
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:?usage: scripts/sign-local.sh path/to/Kite.app}"
APP_ENTITLEMENTS="$ROOT/Embark/App/Kite.entitlements"
HELPER_ENTITLEMENTS="$ROOT/Embark/Engine/CEF/KiteHelper.entitlements"
TEAM_ID="${DEVELOPMENT_TEAM:-4TK5PNR392}"
BUNDLE_ID="com.chiranjeebhub.kite"
ICLOUD_CONTAINER="iCloud.com.chiranjeebhub.kite"

FALLBACK_NAME="Embark Local Dev"
SIGNING_DIR="$HOME/Library/Application Support/Embark/Signing"
FALLBACK_KEYCHAIN="$SIGNING_DIR/embark-signing.keychain-db"
FALLBACK_PASSWORD_FILE="$SIGNING_DIR/keychain-password"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

MODE=""
SIGN_ARGS=()
DISPLAY_NAME=""

if [ -n "${EMBARK_SIGNING_P12:-}" ]; then
  # CI / imported identity in a temporary keychain.
  CI_KEYCHAIN="$WORK/ci-signing.keychain-db"
  CI_PASSWORD="$(openssl rand -hex 24)"
  printf '%s' "$EMBARK_SIGNING_P12" | base64 --decode > "$WORK/identity.p12"
  security create-keychain -p "$CI_PASSWORD" "$CI_KEYCHAIN"
  security set-keychain-settings "$CI_KEYCHAIN"
  security unlock-keychain -p "$CI_PASSWORD" "$CI_KEYCHAIN"
  security import "$WORK/identity.p12" -k "$CI_KEYCHAIN" -P "${EMBARK_SIGNING_P12_PASSWORD:?}" -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$CI_PASSWORD" "$CI_KEYCHAIN" >/dev/null
  trap 'security delete-keychain "$CI_KEYCHAIN" 2>/dev/null || true; rm -rf "$WORK"' EXIT

  DEVID_LINE="$(security find-identity -v -p codesigning "$CI_KEYCHAIN" | grep "Developer ID Application" | head -n 1 || true)"
  if [ -n "$DEVID_LINE" ]; then
    HASH="$(printf '%s' "$DEVID_LINE" | awk '{print $2}')"
    DISPLAY_NAME="$(printf '%s' "$DEVID_LINE" | sed -E 's/.*"([^"]+)".*/\1/')"
    MODE="devid"
    SIGN_ARGS=(--force --sign "$HASH" --keychain "$CI_KEYCHAIN" --options runtime --timestamp)
  else
    HASH="$(security find-certificate -c "$FALLBACK_NAME" -Z "$CI_KEYCHAIN" | awk '/SHA-1 hash:/ { print $3 }')"
    DISPLAY_NAME="$FALLBACK_NAME"
    MODE="selfsigned"
    SIGN_ARGS=(--force --sign "$HASH" --keychain "$CI_KEYCHAIN" --timestamp=none)
  fi
else
  # Prefer an installed Apple Developer ID Application identity in the login keychain.
  if [ -n "${SIGNING_IDENTITY:-}" ]; then
    DEVID_LINE="$(security find-identity -v -p codesigning | grep "$SIGNING_IDENTITY" | head -n 1 || true)"
  else
    DEVID_LINE="$(security find-identity -v -p codesigning | grep "Developer ID Application:.*($TEAM_ID)" | head -n 1 || true)"
  fi

  if [ -n "$DEVID_LINE" ]; then
    HASH="$(printf '%s' "$DEVID_LINE" | awk '{print $2}')"
    DISPLAY_NAME="$(printf '%s' "$DEVID_LINE" | sed -E 's/.*"([^"]+)".*/\1/')"
    MODE="devid"
    SIGN_ARGS=(--force --sign "$HASH" --options runtime --timestamp)
  else
    # Self-signed fallback for contributors without a paid Apple Developer account.
    if [ ! -f "$FALLBACK_KEYCHAIN" ]; then
      echo "Creating the \"$FALLBACK_NAME\" signing identity in $FALLBACK_KEYCHAIN"
      mkdir -p "$SIGNING_DIR"
      chmod 700 "$SIGNING_DIR"
      (umask 077; openssl rand -hex 24 > "$FALLBACK_PASSWORD_FILE")
      PASSWORD="$(cat "$FALLBACK_PASSWORD_FILE")"
      openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$FALLBACK_NAME" \
        -keyout "$WORK/key.pem" -out "$WORK/cert.pem" \
        -addext "basicConstraints=critical,CA:false" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null
      openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$FALLBACK_NAME" \
        -out "$WORK/identity.p12" -passout "pass:$PASSWORD"
      security create-keychain -p "$PASSWORD" "$FALLBACK_KEYCHAIN"
      security set-keychain-settings "$FALLBACK_KEYCHAIN"
      security import "$WORK/identity.p12" -k "$FALLBACK_KEYCHAIN" -P "$PASSWORD" -T /usr/bin/codesign -T /usr/bin/security >/dev/null
      security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASSWORD" "$FALLBACK_KEYCHAIN" >/dev/null
      (umask 077; cp "$WORK/identity.p12" "$SIGNING_DIR/identity.p12")
    fi
    security unlock-keychain -p "$(cat "$FALLBACK_PASSWORD_FILE")" "$FALLBACK_KEYCHAIN"
    HASH="$(security find-certificate -c "$FALLBACK_NAME" -Z "$FALLBACK_KEYCHAIN" | awk '/SHA-1 hash:/ { print $3 }')"
    DISPLAY_NAME="$FALLBACK_NAME"
    MODE="selfsigned"
    SIGN_ARGS=(--force --sign "$HASH" --keychain "$FALLBACK_KEYCHAIN" --timestamp=none)
  fi
fi

# For Developer ID builds, embed the matching Direct Distribution provisioning profile (if available)
# so macOS AMFI authorizes restricted entitlements like iCloud Documents.
EMBEDDED_PROFILE="$APP/Contents/embedded.provisionprofile"
HAS_ICLOUD_PROFILE=0

if [ "$MODE" = "devid" ]; then
  if [ -n "${EMBARK_PROVISION_PROFILE_B64:-}" ]; then
    printf '%s' "$EMBARK_PROVISION_PROFILE_B64" | base64 --decode > "$EMBEDDED_PROFILE"
  elif [ ! -f "$EMBEDDED_PROFILE" ]; then
    PROFILES_DIR="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
    if [ -d "$PROFILES_DIR" ]; then
      BEST_PROFILE=""
      BEST_MTIME=0
      for prof in "$PROFILES_DIR"/*.provisionprofile; do
        [ -f "$prof" ] || continue
        xml="$(security cms -D -i "$prof" 2>/dev/null || true)"
        [ -n "$xml" ] || continue
        app_id="$(printf '%s' "$xml" | plutil -extract Entitlements.com\.apple\.application-identifier raw - 2>/dev/null || true)"
        prof_name="$(printf '%s' "$xml" | plutil -extract Name raw - 2>/dev/null || true)"
        if [ "$app_id" = "$TEAM_ID.$BUNDLE_ID" ] && [[ "$prof_name" == *"Direct"* || "$prof_name" == *"Developer ID"* ]]; then
          mtime="$(stat -f %m "$prof")"
          if [ "$mtime" -gt "$BEST_MTIME" ]; then
            BEST_MTIME="$mtime"
            BEST_PROFILE="$prof"
          fi
        fi
      done
      if [ -n "$BEST_PROFILE" ]; then
        cp "$BEST_PROFILE" "$EMBEDDED_PROFILE"
        echo "Embedded provisioning profile: $(basename "$BEST_PROFILE")"
      fi
    fi
  fi

  if [ -f "$EMBEDDED_PROFILE" ]; then
    prof_xml="$(security cms -D -i "$EMBEDDED_PROFILE" 2>/dev/null || true)"
    if printf '%s' "$prof_xml" | grep -q "$ICLOUD_CONTAINER"; then
      HAS_ICLOUD_PROFILE=1
    fi
  fi
fi

# Prepare final app entitlements: keep iCloud entitlements only when backed by an authorizing
# Apple provisioning profile, otherwise strip them so AMFI never rejects launch.
FINAL_APP_ENTITLEMENTS="$WORK/Kite.entitlements"
cp "$APP_ENTITLEMENTS" "$FINAL_APP_ENTITLEMENTS"
if [ "$HAS_ICLOUD_PROFILE" -ne 1 ]; then
  for key in com.apple.developer.icloud-services com.apple.developer.icloud-container-identifiers com.apple.developer.ubiquity-container-identifiers; do
    # PlistBuddy (not plutil -remove): plutil treats the dots in these keys as a key path.
    /usr/libexec/PlistBuddy -c "Delete :$key" "$FINAL_APP_ENTITLEMENTS" 2>/dev/null || true
  done
  if grep -qE 'com\.apple\.developer\.(icloud|ubiquity)' "$FINAL_APP_ENTITLEMENTS"; then
    echo "Error: failed to strip iCloud entitlements; the app would be rejected at launch." >&2
    exit 1
  fi
  if [ "$MODE" = "devid" ]; then
    echo "Warning: No Direct provisioning profile authorizing $ICLOUD_CONTAINER found; signing without iCloud entitlements."
  fi
else
  echo "iCloud container $ICLOUD_CONTAINER authorized by embedded provisioning profile."
fi

sign() { codesign "${SIGN_ARGS[@]}" "$@"; }

# Inside out: CEF libraries, CEF framework, helper apps, Sparkle, then Kite.app.
FW="$APP/Contents/Frameworks/Chromium Embedded Framework.framework"
for lib in "$FW"/Versions/A/Libraries/*.dylib; do sign "$lib"; done
sign "$FW"
for helper in "$APP"/Contents/Frameworks/*.app; do
  sign --entitlements "$HELPER_ENTITLEMENTS" "$helper"
done

SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
if [ -d "$SPARKLE" ]; then
  for xpc in "$SPARKLE"/Versions/B/XPCServices/*.xpc; do
    if [ -e "$xpc" ]; then sign --preserve-metadata=entitlements "$xpc"; fi
  done
  sign "$SPARKLE/Versions/B/Autoupdate"
  sign "$SPARKLE/Versions/B/Updater.app"
  sign "$SPARKLE"
fi

sign --entitlements "$FINAL_APP_ENTITLEMENTS" "$APP"

codesign --verify --deep --strict "$APP"
echo "Signed $APP as \"$DISPLAY_NAME\" (mode=$MODE, icloud=$HAS_ICLOUD_PROFILE)"
