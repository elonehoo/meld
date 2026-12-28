#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 || ${1##*/} != Meld.app || $2 != *.dmg ]]; then
  echo "Usage: $0 /path/to/Meld.app /path/to/Meld-0.0.2-Universal.dmg" >&2
  exit 2
fi
codesign --verify --strict "$1"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/meld-dmg.XXXXXXXX")"
trap 'rm -rf "$TEMP_DIR"' EXIT

# dmgbuild 2 requires Python 3.11 or later. Pin all three PyPI wheels.
python3 -I -m venv "$TEMP_DIR/venv"
PYTHON="$TEMP_DIR/venv/bin/python"
cat > "$TEMP_DIR/requirements.txt" <<'EOF'
dmgbuild==2.0.0 --hash=sha256:3d4f33f3a0def7ae2a43701a40aa6ae341f90445433694abd4bc67aab779d2f8
ds_store==1.3.4 --hash=sha256:6d8ae662921846c96b03c244a92aab19a5b4fb3d9cada118fc83cace9250f049
mac_alias==2.2.4 --hash=sha256:c20f95f75d7f966dd8ea2f84c317d4ff4abee0db9cc8a13b454891c15aa04226
EOF
"$PYTHON" -I -m pip --isolated --disable-pip-version-check install \
  --only-binary=:all: --require-hashes -r "$TEMP_DIR/requirements.txt"

"$PYTHON" -I - "$1" "$SCRIPT_DIR/dmg/background.tiff" "$TEMP_DIR/Meld.dmg" <<'PY'
import os
import sys
from dmgbuild import build_dmg

app, background, output = sys.argv[1:]
build_dmg(output, "Meld", settings={
    "format": "ULFO",
    "filesystem": "HFS+",
    "size": "48m",
    "files": [app],
    "symlinks": {"Applications": "/Applications"},
    "icon": os.path.join(app, "Contents", "Resources", "Meld.icns"),
    "background": background,
    "window_rect": ((260, 155), (640, 400)),
    "icon_locations": {"Meld.app": (168, 193), "Applications": (472, 193)},
    "icon_size": 104,
    "text_size": 14,
})
PY

mkdir -p "$(dirname "$2")"
mv "$TEMP_DIR/Meld.dmg" "$2"
