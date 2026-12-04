#!/usr/bin/env bash
# Writes the Sparkle appcast for a release: one item per Mac download, each signed with the
# EdDSA key, with that version's CHANGELOG section as the release notes (Markdown).
#
#   SPARKLE_ED_PRIVATE_KEY=... scripts/appcast.sh <sign_update> <version> <build> <Apple Silicon dmg> <Intel dmg> > appcast.xml
#
# The app reads it from https://github.com/belugaming/Tapline/releases/latest/download/appcast.xml,
# which GitHub points at the newest release that is not a pre-release.
#
# Both items have the same version. The Apple Silicon one comes first and requires arm64:
# Sparkle takes the first of equal versions, so Apple Silicon Macs get it, and Intel Macs,
# which skip it, get the Intel one.
set -euo pipefail
cd "$(dirname "$0")/.."

usage="usage: $0 <sign_update> <version> <build> <Apple Silicon dmg> <Intel dmg>"
sign_update="${1:?$usage}"
version="${2:?$usage}"
build="${3:?$usage}"
dmg_arm="${4:?$usage}"
dmg_intel="${5:?$usage}"
[[ -n "${SPARKLE_ED_PRIVATE_KEY:-}" ]] || { echo "error: SPARKLE_ED_PRIVATE_KEY is not set" >&2; exit 1; }

minimum="$(awk -F'"' '/^ *MACOSX_DEPLOYMENT_TARGET:/ { print $2; exit }' project.yml)"
notes="$(scripts/changelog-section.sh "$version")"
# A CDATA section ends at "]]>"; split it if the notes ever contain one.
notes="${notes//]]>/]]]]><![CDATA[>}"
date="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"

# item <dmg> <label> <extra elements>
item() {
  local dmg="$1" label="$2" extra="$3" attributes name url
  # sign_update prints: sparkle:edSignature="..." length="..."
  attributes="$(printf '%s' "$SPARKLE_ED_PRIVATE_KEY" | tr -d '[:space:]' | "$sign_update" --ed-key-file - "$dmg")"
  [[ "$attributes" == *'sparkle:edSignature="'* && "$attributes" == *'length="'* ]] || { echo "error: sign_update printed: $attributes" >&2; exit 1; }
  name="$(basename "$dmg")"
  url="https://github.com/belugaming/Tapline/releases/download/v$version/$name"
  cat <<XML
    <item>
      <title>Tapline $version ($label)</title>
      <pubDate>$date</pubDate>
      <sparkle:version>$build</sparkle:version>
      <sparkle:shortVersionString>$version</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$minimum</sparkle:minimumSystemVersion>$extra
      <description sparkle:format="markdown"><![CDATA[$notes]]></description>
      <enclosure url="$url" type="application/x-apple-diskimage" $attributes />
    </item>
XML
}

arm_item="$(item "$dmg_arm" "Apple Silicon" $'\n      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>')"
intel_item="$(item "$dmg_intel" "Intel" "")"

cat <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Tapline</title>
    <link>https://github.com/belugaming/Tapline</link>
$arm_item
$intel_item
  </channel>
</rss>
XML
