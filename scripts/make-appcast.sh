#!/usr/bin/env bash
# Writes the Sparkle appcast for one release to stdout. The release script / workflow uploads
# it next to the zip, and Kite reads it from releases/latest/download/appcast.xml.
#
# Usage: scripts/make-appcast.sh VERSION BUILD ZIP_URL 'sparkle:edSignature="…" length="…"' [NOTES_HTML] [DELTAS_XML]
#   The 4th argument is what Sparkle's sign_update prints for the zip. DELTAS_XML is one
#   <enclosure sparkle:deltaFrom="…"> line per delta update, from release.sh.
set -euo pipefail

VERSION="${1:?version}"
BUILD="${2:?build number}"
ZIP_URL="${3:?zip url}"
SIGNATURE="${4:?sign_update output}"
NOTES_HTML="${5:-}"
DELTAS_XML="${6:-}"
DELTAS=""
if [ -n "$DELTAS_XML" ]; then
  DELTAS="      <sparkle:deltas>
$DELTAS_XML      </sparkle:deltas>"
fi
REPO_URL="https://github.com/chiranjeebhub/embark-browser"

if [ -n "$NOTES_HTML" ]; then
  DESCRIPTION="$NOTES_HTML<p><a href=\"$REPO_URL/releases/tag/v$VERSION\">Full release notes</a></p>"
else
  DESCRIPTION="<p>See what’s new in <a href=\"$REPO_URL/releases/tag/v$VERSION\">the release notes</a>.</p>"
fi

cat <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Kite</title>
    <link>$REPO_URL</link>
    <item>
      <title>Kite $VERSION</title>
      <pubDate>$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>26.0</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <description><![CDATA[$DESCRIPTION]]></description>
      <enclosure url="$ZIP_URL" type="application/octet-stream" $SIGNATURE />
$DELTAS
    </item>
  </channel>
</rss>
XML
