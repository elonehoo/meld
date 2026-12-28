#!/usr/bin/env bash
set -euo pipefail
MODE="${1:-run}"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"
APP="$ROOT_DIR/dist/Meld.app"
BIN="$APP/Contents/MacOS/Meld"
CONFIG="${CONFIGURATION:-debug}"

# Keep the same development identity across rebuilds. With ad hoc signing
# macOS ties a privacy grant to just one build of the executable.
IDENTITY="${CODE_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY="$(security find-identity -v -p codesigning | awk '/"Apple Development: / {key=$2; n++} END {if(n==1) print key}')"
  if [[ -z "$IDENTITY" ]]; then
    if [[ -d "$APP" ]] && codesign -dv "$APP" 2>&1 | grep -q '^Authority='; then
      echo 'Set CODE_SIGN_IDENTITY to the original development identity to preserve access.' >&2
      exit 1
    fi
    echo 'No unique Apple Development identity. Ad hoc builds may require new permissions.' >&2
    IDENTITY="-"
  fi
fi
swift build -c "$CONFIG" --product Meld
PRODUCT="$(swift build -c "$CONFIG" --show-bin-path)/Meld"
TEMP_DIR="$(mktemp -d "$ROOT_DIR/.build/bundle.XXXXXXXX")"
trap 'rm -rf "$TEMP_DIR"' EXIT
STAGED="$TEMP_DIR/Meld.app"
mkdir -p "$STAGED/Contents/MacOS" "$STAGED/Contents/Resources"
cp "$PRODUCT" "$STAGED/Contents/MacOS/Meld"
cp Resources/Info.plist "$STAGED/Contents/Info.plist"
plutil -insert MeldUpdatesDisabled -bool true "$STAGED/Contents/Info.plist"
if [[ ! -e .build/Meld.icns || script/icon.swift -nt .build/Meld.icns ]]; then
  swift script/icon.swift
  iconutil -c icns .build/Meld.iconset -o .build/Meld.icns
fi
cp .build/Meld.icns "$STAGED/Contents/Resources/"
script/sparkle.sh embed "$STAGED" .build
script/sparkle.sh sign "$STAGED" "$IDENTITY" --timestamp=none
codesign --force --timestamp=none --sign "$IDENTITY" "$STAGED"
codesign --verify --deep --strict "$STAGED"

# Stop only this project’s instance, allowing it to restore its managed windows.
for pid in $(pgrep -x Meld || true); do
  if [[ "$(ps -p "$pid" -o comm=)" == "$BIN" ]]; then
    if [[ "$MODE" == --build || "$MODE" == build ]]; then
      echo "Meld is running from $APP. Quit it before replacing that copy." >&2
      exit 1
    fi
    kill -TERM "$pid"
    for _ in {1..100}; do
      kill -0 "$pid" 2>/dev/null || break
      sleep .1
    done
    if kill -0 "$pid" 2>/dev/null; then echo 'Meld is still running.' >&2; exit 1; fi
  fi
done

mkdir -p "$ROOT_DIR/dist"
if [[ -e "$APP" ]]; then mv "$APP" "$TEMP_DIR/previous.app"; fi
if ! mv "$STAGED" "$APP"; then
  if [[ -e "$TEMP_DIR/previous.app" ]]; then mv "$TEMP_DIR/previous.app" "$APP"; fi
  exit 1
fi

open_app() { /usr/bin/open -n "$APP"; }
case "$MODE" in
  run) open_app ;;
  --build|build) echo "$APP" ;;
  --debug|debug) lldb -- "$BIN" ;;
  --logs|logs) open_app; /usr/bin/log stream --info --style compact --predicate 'process == "Meld"' ;;
  --telemetry|telemetry) open_app; /usr/bin/log stream --info --style compact --predicate 'subsystem == "com.elonehoo.Meld"' ;;
  --verify|verify) open_app; sleep 1; pgrep -x Meld ;;
  *) echo "usage: $0 [run|--build|--debug|--logs|--telemetry|--verify]" >&2; exit 2 ;;
esac
