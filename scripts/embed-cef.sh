#!/usr/bin/env bash
# Xcode build phase for EmbarkChromium: copies the Chromium framework and the helper apps
# into Embark.app/Contents/Frameworks, where CEF expects them.
set -euo pipefail

APP="$TARGET_BUILD_DIR/$WRAPPER_NAME"
FRAMEWORKS="$APP/Contents/Frameworks"
CEF_FRAMEWORK="$SRCROOT/Vendor/cef/$CONFIGURATION/Chromium Embedded Framework.framework"
[ -d "$CEF_FRAMEWORK" ] || CEF_FRAMEWORK="$SRCROOT/Vendor/cef/Release/Chromium Embedded Framework.framework"
HELPER="$BUILD_DIR/$CONFIGURATION/Kite Helper.app"

mkdir -p "$FRAMEWORKS"
FW="$FRAMEWORKS/Chromium Embedded Framework.framework"
rm -rf "${FW:?}"
cp -R "$CEF_FRAMEWORK" "$FRAMEWORKS/"

# CEF ships a flat framework (binary, Libraries/ and Resources/ at the top level), which Xcode's
# bundle validation rejects. Rebuild it in the standard versioned layout with top-level symlinks,
# so the paths Chromium uses still resolve.
if [ ! -d "$FW/Versions" ]; then
  mkdir -p "$FW/Versions/A"
  for entry in "$FW"/*; do
    [ "$(basename "$entry")" = "Versions" ] && continue
    mv "$entry" "$FW/Versions/A/"
  done
  ln -s A "$FW/Versions/Current"
  for entry in "$FW/Versions/A"/*; do
    ln -s "Versions/Current/$(basename "$entry")" "$FW/$(basename "$entry")"
  done
fi

# Prune non-English Chromium UI locale packs (~49 MB). icudtl.dat stays untouched so all
# international websites, Unicode, fonts, and JS Intl APIs work identically.
for lproj in "$FW/Versions/A/Resources/"*.lproj; do
  [ -d "$lproj" ] || continue
  case "$(basename "$lproj")" in
    en.lproj|en_GB.lproj) ;;
    *) rm -rf "$lproj" ;;
  esac
done

# Thin universal Sparkle binaries to the active architecture and drop unused Sparkle locales.
SPARKLE="$FRAMEWORKS/Sparkle.framework"
if [ -d "$SPARKLE" ]; then
  if [ "${ARCHS:-}" = "arm64" ] || [ "${ARCHS:-}" = "x86_64" ]; then
    for bin in \
      "$SPARKLE/Versions/B/Sparkle" \
      "$SPARKLE/Versions/B/Autoupdate" \
      "$SPARKLE/Versions/B/Updater.app/Contents/MacOS/Updater" \
      "$SPARKLE/Versions/B/XPCServices/Downloader.xpc/Contents/MacOS/Downloader" \
      "$SPARKLE/Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer"; do
      if [ -f "$bin" ] && lipo -info "$bin" 2>/dev/null | grep -q "Architectures in the fat file"; then
        lipo -thin "$ARCHS" "$bin" -output "${bin}.thin" && mv "${bin}.thin" "$bin"
      fi
    done
  fi
  for lproj in "$SPARKLE/Versions/B/Resources/"*.lproj "$SPARKLE/Versions/B/Updater.app/Contents/Resources/"*.lproj; do
    [ -d "$lproj" ] || continue
    case "$(basename "$lproj")" in
      en.lproj|en_GB.lproj|Base.lproj) ;;
      *) rm -rf "$lproj" ;;
    esac
  done
fi

# Chromium launches differently named helpers for each process type.
for suffix in "" " (GPU)" " (Renderer)" " (Plugin)" " (Alerts)"; do
  name="Kite Helper$suffix"
  id_suffix=$(echo "$suffix" | tr -d ' ()' | tr '[:upper:]' '[:lower:]')
  dest="$FRAMEWORKS/$name.app"
  rm -rf "$dest"
  cp -R "$HELPER" "$dest"
  if [ "$name" != "Kite Helper" ]; then
    mv "$dest/Contents/MacOS/Kite Helper" "$dest/Contents/MacOS/$name"
  fi
  plutil -replace CFBundleExecutable -string "$name" "$dest/Contents/Info.plist"
  plutil -replace CFBundleName -string "$name" "$dest/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string "com.chiranjeebhub.kite.helper${id_suffix:+.$id_suffix}" "$dest/Contents/Info.plist"
done

# A CEF built with proprietary codecs (scripts/build-cef.sh) plays H.264 itself, so Embark keeps
# H.264-only sites on Chromium instead of moving them to WebKit (see ProtectedMedia).
# (A marker file, not an Info.plist key: this phase can run before Xcode writes Info.plist.)
mkdir -p "$APP/Contents/Resources"
if [ -f "$SRCROOT/Vendor/cef/EMBARK_H264" ]; then
  touch "$APP/Contents/Resources/EMBARK_H264"
else
  rm -f "$APP/Contents/Resources/EMBARK_H264"
fi
