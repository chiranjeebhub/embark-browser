#!/usr/bin/env bash
# Builds, signs (Apple Developer ID + Hardened Runtime + iCloud provisioning), optionally
# notarizes, packages, and publishes a Kite release to GitHub Releases with a signed Sparkle
# appcast.xml so installed copies update themselves in-app.
#
# Usage:
#   scripts/release.sh 0.2.0
#   scripts/release.sh 0.2.0 --notes "iCloud Sync and Apple Developer ID signing."
#   scripts/release.sh 0.2.0 --replace   # overwrite an existing release of the same tag
#
# Optional notarization:
#   Store Apple notarytool credentials once:
#     xcrun notarytool store-credentials kite-notary --apple-id YOU@EMAIL --team-id 4TK5PNR392
#   Then scripts/release.sh automatically notarizes & staples every release (or pass --skip-notarize).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

REPO="${REPO:-chiranjeebhub/embark-browser}"
SPARKLE_VERSION=2.9.6
ACCOUNT=dev.embark.browser
NOTARY_PROFILE="${NOTARY_PROFILE:-kite-notary}"

VERSION=""
NOTES=""
REPLACE=0
ALLOW_DIRTY=0
SKIP_NOTARIZE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --notes)
      NOTES="${2:?missing value for --notes}"
      shift 2
      ;;
    --replace)
      REPLACE=1
      shift
      ;;
    --allow-dirty)
      ALLOW_DIRTY=1
      shift
      ;;
    --skip-notarize)
      SKIP_NOTARIZE=1
      shift
      ;;
    -h|--help)
      sed -n '2,15p' "$0"
      exit 0
      ;;
    *)
      if [ -z "$VERSION" ]; then
        VERSION="${1#v}"
      else
        echo "Unexpected argument: $1" >&2
        exit 1
      fi
      shift
      ;;
  esac
done

if [ -z "$VERSION" ] || ! [[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]]; then
  echo "Usage: scripts/release.sh <version> [--notes \"...\"] [--replace] [--skip-notarize]" >&2
  echo "Example: scripts/release.sh 0.2.0" >&2
  exit 1
fi

gh auth status >/dev/null || { echo "Sign in with 'gh auth login' first." >&2; exit 1; }

if [ "$ALLOW_DIRTY" -eq 0 ] && [ -n "$(git status --porcelain)" ]; then
  echo "Working tree has uncommitted changes. Commit and push first (or pass --allow-dirty)." >&2
  exit 1
fi

TAG="v$VERSION"
SHA="$(git rev-parse HEAD)"
BUILD="$(git rev-list --count HEAD)"
OUT_DIR="$ROOT/build/release"
# ".noindex" keeps Spotlight from listing the build as a second Kite while it is made.
DERIVED="$ROOT/build/DerivedData.noindex"
TOOLS="$ROOT/build/sparkle-tools/$SPARKLE_VERSION"

mkdir -p "$OUT_DIR" "$TOOLS"

if [ ! -x "$TOOLS/bin/sign_update" ] || [ ! -x "$TOOLS/bin/BinaryDelta" ]; then
  echo "Downloading Sparkle $SPARKLE_VERSION signing and delta tools..."
  curl -fsSL "https://github.com/sparkle-project/Sparkle/releases/download/$SPARKLE_VERSION/Sparkle-$SPARKLE_VERSION.tar.xz" \
    | tar -xJ -C "$TOOLS" ./bin/sign_update ./bin/BinaryDelta
fi

if command -v xcodegen >/dev/null 2>&1; then
  echo "Syncing Xcode project..."
  xcodegen generate >/dev/null
fi

echo "Building Kite $VERSION (build $BUILD)..."
xcodebuild \
  -project Embark.xcodeproj \
  -scheme EmbarkChromium \
  -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$DERIVED" \
  ARCHS=arm64 \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD" \
  CODE_SIGNING_ALLOWED=NO \
  -quiet \
  build

APP="$DERIVED/Build/Products/Release-chromium/Kite.app"
[ -d "$APP" ] || { echo "Expected built app at $APP" >&2; exit 1; }

echo "Signing Kite.app..."
scripts/sign-local.sh "$APP"

ZIP="$OUT_DIR/Kite-$VERSION.zip"
DMG="$OUT_DIR/Kite-$VERSION.dmg"
APPCAST="$OUT_DIR/appcast.xml"

rm -f "$ZIP" "$DMG" "$APPCAST"

# Notarize if a notarytool keychain profile is configured on this Mac.
NOTARIZED=0
if [ "$SKIP_NOTARIZE" -eq 0 ] && xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1; then
  echo "Submitting Kite.app for Apple notarization (profile: $NOTARY_PROFILE)..."
  ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  echo "Stapling notarization ticket to Kite.app..."
  xcrun stapler staple "$APP"
  rm -f "$ZIP"
  NOTARIZED=1
else
  echo "Note: Skipping notarization (no notarytool profile '$NOTARY_PROFILE')."
  echo "      Enable once with: xcrun notarytool store-credentials $NOTARY_PROFILE --apple-id <your-apple-id> --team-id 4TK5PNR392"
fi

echo "Packaging ${ZIP} and ${DMG}..."
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
scripts/make-dmg.sh "$APP" "$DMG"

# Sign the disk image with the app's Developer ID so Gatekeeper accepts the DMG itself.
DMG_IDENTITY="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=\(Developer ID Application: .*\)$/\1/p' | head -n 1)"
if [ -n "$DMG_IDENTITY" ]; then
  echo "Signing ${DMG} as \"$DMG_IDENTITY\"..."
  codesign --force --sign "$DMG_IDENTITY" --timestamp "$DMG"
fi

if [ "$NOTARIZED" -eq 1 ]; then
  echo "Notarizing and stapling ${DMG}..."
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi

# Delta updates: a patch from each of the last few releases to this one, so updating
# downloads only what changed (usually a few MB) instead of the whole app. Sparkle picks the
# one matching the installed build and falls back to the full zip otherwise.
DELTA_COUNT="${DELTA_COUNT:-3}"
DELTA_FILES=()
DELTAS_XML=""
DELTA_WORK="$(mktemp -d)"
for OLD_TAG in $(gh release list --repo "$REPO" --limit 20 --json tagName -q '.[].tagName' | grep -v "^$TAG\$" | head -n "$DELTA_COUNT"); do
  OLD_VERSION="${OLD_TAG#v}"
  OLD_ZIP="$OUT_DIR/Kite-$OLD_VERSION.zip"
  if [ ! -f "$OLD_ZIP" ]; then
    gh release download "$OLD_TAG" --repo "$REPO" --pattern "Kite-$OLD_VERSION.zip" --dir "$DELTA_WORK" >/dev/null 2>&1 || continue
    OLD_ZIP="$DELTA_WORK/Kite-$OLD_VERSION.zip"
  fi
  rm -rf "$DELTA_WORK/old"
  mkdir -p "$DELTA_WORK/old"
  ditto -x -k "$OLD_ZIP" "$DELTA_WORK/old" || continue
  OLD_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$DELTA_WORK/old/Kite.app/Contents/Info.plist" 2>/dev/null || true)"
  [ -n "$OLD_BUILD" ] && [ "$OLD_BUILD" != "$BUILD" ] || continue
  DELTA="$OUT_DIR/Kite-$VERSION-from-$OLD_BUILD.delta"
  rm -f "$DELTA"
  echo "Making delta update from $OLD_VERSION (build $OLD_BUILD)..."
  if "$TOOLS/bin/BinaryDelta" create "$DELTA_WORK/old/Kite.app" "$APP" "$DELTA" >/dev/null; then
    DELTA_SIGNATURE="$("$TOOLS/bin/sign_update" --account "$ACCOUNT" "$DELTA")"
    DELTA_URL="https://github.com/$REPO/releases/download/$TAG/$(basename "$DELTA")"
    DELTAS_XML+="        <enclosure url=\"$DELTA_URL\" sparkle:version=\"$BUILD\" sparkle:shortVersionString=\"$VERSION\" sparkle:deltaFrom=\"$OLD_BUILD\" type=\"application/octet-stream\" $DELTA_SIGNATURE />"$'\n'
    DELTA_FILES+=("$DELTA")
    echo "  $(basename "$DELTA"): $(du -h "$DELTA" | cut -f1)"
  else
    echo "  Skipped: BinaryDelta failed for $OLD_VERSION."
  fi
done
rm -rf "$DELTA_WORK"

# Unregister and delete DerivedData so Spotlight never indexes a duplicate Kite.app.
LSREG="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
"$LSREG" -u "$APP" 2>/dev/null || true
rm -rf "$DERIVED"

echo "Signing update archive with Sparkle EdDSA key..."
SIGNATURE="$("$TOOLS/bin/sign_update" --account "$ACCOUNT" "$ZIP")"
echo "  $SIGNATURE"

ZIP_URL="https://github.com/$REPO/releases/download/$TAG/Kite-$VERSION.zip"
NOTES_HTML=""
if [ -n "$NOTES" ]; then
  ESCAPED_NOTES="$(python3 -c 'import html, sys; print(html.escape(sys.argv[1]).replace("\n", "<br/>"))' "$NOTES")"
  NOTES_HTML="<p>$ESCAPED_NOTES</p>"
fi

scripts/make-appcast.sh "$VERSION" "$BUILD" "$ZIP_URL" "$SIGNATURE" "$NOTES_HTML" "$DELTAS_XML" > "$APPCAST"

if gh release view "$TAG" --repo "$REPO" >/dev/null 2>&1; then
  if [ "$REPLACE" -eq 1 ]; then
    echo "Replacing existing release ${TAG}..."
    gh release upload "$TAG" "$DMG" "$ZIP" "$APPCAST" ${DELTA_FILES[@]+"${DELTA_FILES[@]}"} --repo "$REPO" --clobber
    if [ -n "$NOTES" ]; then
      gh release edit "$TAG" --repo "$REPO" --title "Kite $VERSION" --notes "$NOTES"
    fi
  else
    echo "Release $TAG already exists on $REPO. Pass --replace to overwrite or bump the version." >&2
    exit 1
  fi
else
  echo "Publishing GitHub Release ${TAG}..."
  if [ -n "$NOTES" ]; then
    gh release create "$TAG" "$DMG" "$ZIP" "$APPCAST" ${DELTA_FILES[@]+"${DELTA_FILES[@]}"} \
      --repo "$REPO" \
      --target "$SHA" \
      --title "Kite $VERSION" \
      --notes "$NOTES"
  else
    gh release create "$TAG" "$DMG" "$ZIP" "$APPCAST" ${DELTA_FILES[@]+"${DELTA_FILES[@]}"} \
      --repo "$REPO" \
      --target "$SHA" \
      --title "Kite $VERSION" \
      --generate-notes
  fi
fi

cat <<DONE

Published Kite $VERSION (build $BUILD)!
  Release: https://github.com/$REPO/releases/tag/$TAG
  Appcast: https://github.com/$REPO/releases/latest/download/appcast.xml
  Notarized: $NOTARIZED
  Artifacts: $DMG, $ZIP
DONE
