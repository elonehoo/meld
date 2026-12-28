#!/usr/bin/env bash
# Sign the final, stapled DMG. Any change to its bytes invalidates this feed.
set -euo pipefail
key="${SPARKLE_PRIVATE_KEY:-}"
unset SPARKLE_PRIVATE_KEY
if [[ -z "$key" ]]; then
  echo "Missing Meld Sparkle signing key" >&2
  exit 1
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
tools="$root/.build/artifacts/sparkle/Sparkle/bin"
plist="${1:?Expected the distribution app}/Contents/Info.plist"
dmg="${2:?Expected the final DMG}"
version="$(plutil -extract CFBundleShortVersionString raw "$plist")"
name="Meld-$version-Universal.dmg"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || "${dmg##*/}" != "$name" ]]; then
  echo "The DMG name must match Meld's version." >&2
  exit 1
fi

# Give Sparkle only this release, even if dist contains older builds.
work="$(mktemp -d "${TMPDIR:-/tmp}/meld-feed.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
cp "$dmg" "$work/$name"
notes="${3:?Expected the generated changelog}"
test -s "$notes"
cp "$notes" "$work/${name%.dmg}.md"

releases="https://github.com/elonehoo/meld/releases"
prefix="$releases/download/v$version/"
feed="$work/appcast.xml"
printf '%s\n' "$key" | "$tools/generate_appcast" --ed-key-file - \
  --download-url-prefix "$prefix" --link "$releases/tag/v$version" \
  --maximum-deltas 0 --embed-release-notes -o "$feed" "$work"
printf '%s\n' "$key" | "$tools/sign_update" --ed-key-file - --verify "$feed"

# A mismatched signing key can produce a feed without an enclosure signature.
signature="$(python3 -I - "$feed" "$dmg" "$plist" "$prefix$name" "$notes" <<'PY'
import os
import plistlib
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

feed, dmg, plist, url, notes = sys.argv[1:]
with open(plist, "rb") as file:
    info = plistlib.load(file)
sparkle = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
channel = ET.parse(feed).find("channel")
item, = channel.findall("item")
enclosure, = item.findall("enclosure")
if (channel.findtext(sparkle + "bundleIdentifier") != info["CFBundleIdentifier"]
        or item.findtext(sparkle + "version") != info["CFBundleVersion"]
        or item.findtext(sparkle + "shortVersionString") != info["CFBundleShortVersionString"]
        or item.findtext("description", "").strip() != Path(notes).read_text(encoding="utf-8").strip()
        or enclosure.get("url") != url
        or not enclosure.get(sparkle + "edSignature")
        or int(enclosure.get("length")) != os.path.getsize(dmg)):
    raise SystemExit("Sparkle feed does not match the release")
print(enclosure.attrib[sparkle + "edSignature"])
PY
)"
printf '%s\n' "$key" | "$tools/sign_update" --ed-key-file - --verify "$dmg" "$signature"
mv "$feed" "$(dirname "$dmg")/appcast.xml"
