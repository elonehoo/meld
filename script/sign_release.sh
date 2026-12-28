#!/usr/bin/env bash
set -euo pipefail
umask 077
target="${1:?Provide the path to Meld.app or its disk image}"
case "$target" in
  */Meld.app) options=(--options runtime) ;;
  *.dmg) options=(--identifier com.elonehoo.Meld.dmg) ;;
  *) echo "Expected Meld.app or a DMG" >&2; exit 2 ;;
esac
: "${APPLE_TEAM_ID:?}" "${DEV_ID_APP_P12_BASE64:?}" "${DEV_ID_APP_P12_PASSWORD:?}"

# Keep the signing key available only during the codesign step.
previous=()
while IFS= read -r path; do
  [[ -n "$path" ]] && previous+=("$path")
done < <(security list-keychains -d user | sed -E 's/^[[:space:]]*"//;s/"$//')
[[ ${#previous[@]} -gt 0 ]] || { echo "Could not read keychain search list." >&2; exit 1; }
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/meld-sign.XXXXXXXX")"
keychain="$work/temporary.keychain-db"
cleanup() {
  security list-keychains -d user -s "${previous[@]}" || true
  security delete-keychain "$keychain" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

password="$(openssl rand -hex 32)"
security create-keychain -p "$password" "$keychain"
security set-keychain-settings -lut 600 "$keychain"
security unlock-keychain -p "$password" "$keychain"
printf '%s' "$DEV_ID_APP_P12_BASE64" | /usr/bin/base64 -D > "$work/identity.p12"
security import "$work/identity.p12" -k "$keychain" -P "$DEV_ID_APP_P12_PASSWORD" -T /usr/bin/codesign
rm "$work/identity.p12"
unset DEV_ID_APP_P12_BASE64 DEV_ID_APP_P12_PASSWORD
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
# codesign resolves identities through the user search list, including when
# the imported certificate can already be found in the keychain by path.
security list-keychains -d user -s "$keychain" "${previous[@]}"
identity="$(security find-identity -v -p codesigning "$keychain" |
  awk -v team="($APPLE_TEAM_ID)" '/Developer ID Application:/ && index($0,team) {print $2}')"
if [[ ! "$identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
  echo "Expected one valid Developer ID Application identity for the configured team." >&2
  exit 1
fi
if [[ "$target" == */Meld.app ]]; then
  "$(dirname "$0")/sparkle.sh" sign "$target" "$identity" --timestamp
fi
codesign --force --timestamp --sign "$identity" "${options[@]}" "$target"
codesign --verify --deep --strict --all-architectures "$target"
