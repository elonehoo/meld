#!/usr/bin/env bash
set -euo pipefail
dmg="${1:?Provide a signed DMG}"
: "${APPLE_ID:?}" "${APPLE_TEAM_ID:?}" "${APPLE_APP_SPECIFIC_PASSWORD:?}"
codesign --verify --strict "$dmg"
result="$(mktemp "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/meld-notary.XXXXXXXX")"
trap 'rm -f "$result"' EXIT
xcrun notarytool submit "$dmg" --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
  --password "$APPLE_APP_SPECIFIC_PASSWORD" --wait --timeout 30m --output-format plist > "$result"
unset APPLE_ID APPLE_TEAM_ID APPLE_APP_SPECIFIC_PASSWORD
status="$(plutil -extract status raw "$result")"
echo "Apple notarization $(plutil -extract id raw "$result") — $status"
if [[ "$status" != Accepted ]]; then
  echo "The disk image did not pass Apple notarization." >&2
  exit 1
fi

xcrun stapler staple "$dmg"
xcrun stapler validate "$dmg"
codesign --verify --strict "$dmg"
hdiutil verify "$dmg"
spctl --assess --type open --context context:primary-signature -vv "$dmg"
(cd "$(dirname "$dmg")" && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256")
