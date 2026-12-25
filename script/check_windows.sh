#!/usr/bin/env bash
# Opt-in. The terminal must already have Accessibility permission.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
scratch=$(mktemp -d "$PWD/.build/check.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
swiftc script/checks/Fixture.swift -o "$scratch/Fixture" & fixture=$!
swiftc -emit-module -emit-library -module-name MeldCore Sources/MeldCore/*.swift -o "$scratch/libMeldCore.dylib"
swiftc -parse-as-library -I "$scratch" -L "$scratch" -lMeldCore \
  Sources/Meld/{Services,Stores,Models}/*.swift script/checks/Live.swift -o "$scratch/Check" & check=$!
wait "$fixture"
for n in 1 2; do
  dest="$scratch/Fixture$n.app/Contents"
  mkdir -p "$dest/MacOS"
  cp "$scratch/Fixture" "$dest/MacOS/"
  cat > "$dest/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.elonehoo.Meld.Fixture$n</string>
<key>CFBundleExecutable</key><string>Fixture</string>
<key>CFBundleName</key><string>Meld Fixture $n</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
  codesign --force --sign - "$scratch/Fixture$n.app"
done
wait "$check"
"$scratch/Check" "$scratch"
