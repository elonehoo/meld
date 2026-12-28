#!/usr/bin/env bash
# Opt-in. The terminal must already have Accessibility permission.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
scratch=$(mktemp -d "$PWD/.build/check.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
runner=script/checks/Live.swift
# Explicit opt-in only. This test moves the pointer and drags a fixture window.
if [[ "${MELD_CHECK_EDGE_DROP:-0}" == 1 ]]; then runner=script/checks/EdgeDrop.swift; fi
if [[ "${MELD_CHECK_MISSION_CONTROL:-0}" == 1 ]]; then runner=script/checks/MissionControl.swift; fi
swiftc script/checks/Fixture.swift -o "$scratch/Fixture" & fixture=$!
swiftc -emit-module -emit-library -module-name MeldCore Sources/MeldCore/*.swift -o "$scratch/libMeldCore.dylib"
swiftc -parse-as-library -I "$scratch" -L "$scratch" -lMeldCore \
  Sources/Meld/{Services,Stores,Models}/*.swift "$runner" -o "$scratch/Check" & check=$!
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
