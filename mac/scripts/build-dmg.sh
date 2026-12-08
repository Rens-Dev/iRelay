#!/bin/sh
# Builds iRelay.app, then wraps it in "iRelay-<version>.dmg": the app next to an
# Applications shortcut on a background that says to drag it across.
# Usage: scripts/build-dmg.sh https://irelay.your-subdomain.workers.dev [version]
# Needs dmgbuild: python3 -m pip install --user dmgbuild
# (set PYTHON to use another interpreter, e.g. a virtualenv's)
set -eu
PYTHON="${PYTHON:-python3}"

SERVER_URL="${1:?Pass the server URL, e.g. https://irelay.example.workers.dev}"
VERSION="${2:-0.1.0}"
cd "$(dirname "$0")/.."

scripts/build-app.sh "$SERVER_URL" "$VERSION"

# One background file holding both sizes, so the window is sharp on Retina screens.
tiffutil -cathidpicheck dmg/background.png dmg/background@2x.png -out build/background.tiff

DMG="build/iRelay-$VERSION.dmg"
rm -f "$DMG"
"$PYTHON" - "$DMG" <<'PY'
import sys
import dmgbuild

dmgbuild.build_dmg(
    sys.argv[1], "iRelay", settings_file="dmg/settings.py",
    defines={"app": "build/iRelay.app", "background": "build/background.tiff"},
)
PY
echo "Built: $DMG"
