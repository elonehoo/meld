#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Build outside dist/Meld.app so a running development copy is untouched.
app="$PWD/.build/distribution/Meld.app"
if [[ -e "$app" ]]; then
  echo "Move the previous $app before building a new release." >&2
  exit 1
fi

binaries=()
for arch in arm64 x86_64; do
  options=(-c release --triple "$arch-apple-macosx14.0" --scratch-path ".build/release-$arch")
  swift build "${options[@]}" --product Meld
  binaries+=("$(swift build "${options[@]}" --show-bin-path)/Meld")
done

swift script/icon.swift
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
iconutil -c icns .build/Meld.iconset -o "$app/Contents/Resources/Meld.icns"
cp Resources/Info.plist "$app/Contents/"
script/sparkle.sh embed "$app" .build/release-arm64
xcrun lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/Meld"
for arch in arm64 x86_64; do
  xcrun lipo "$app/Contents/MacOS/Meld" -verify_arch "$arch"
done
