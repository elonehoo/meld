#!/usr/bin/env bash
set -euo pipefail

app="${2:?Expected a staged Meld.app}"
framework="$app/Contents/Frameworks/Sparkle.framework"
case "$1" in
  embed)
    # Use the universal binary from SwiftPM, even when building one slice.
    package="${3:?Expected the SwiftPM scratch path}/artifacts/sparkle/Sparkle"
    source="$package/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
    for arch in arm64 x86_64; do
      xcrun lipo "$source/Sparkle" -verify_arch "$arch"
    done
    mkdir -p "$app/Contents/Frameworks"
    ditto --norsrc --noextattr --noqtn "$source" "$framework"
    cp "$package/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
    ;;
  sign)
    # Sparkle 2.6+ requires the Downloader's own entitlements to be preserved.
    # https://sparkle-project.org/documentation/sandboxing/#code-signing
    version="$framework/Versions/B"
    sign=(codesign --force --sign "${3:?Expected a signing identity}" --options runtime "${4:?Expected a timestamp option}")
    "${sign[@]}" "$version/XPCServices/Installer.xpc"
    "${sign[@]}" --preserve-metadata=entitlements "$version/XPCServices/Downloader.xpc"
    "${sign[@]}" "$version/Autoupdate"
    "${sign[@]}" "$version/Updater.app"
    "${sign[@]}" "$framework"
    ;;
  *) echo "Expected embed or sign" >&2; exit 2 ;;
esac
