#!/bin/sh
# Builds "iRelay.app" from the Swift package.
# Usage: scripts/build-app.sh https://irelay.your-subdomain.workers.dev [version]
set -eu

SERVER_URL="${1:?Pass the server URL, e.g. https://irelay.example.workers.dev}"
VERSION="${2:-0.1.0}"
cd "$(dirname "$0")/.."

# Builds for this Mac's chip. UNIVERSAL=1 builds for Apple silicon and Intel (needs Xcode).
ARCH_FLAGS=""
if [ "${UNIVERSAL:-0}" = "1" ]; then ARCH_FLAGS="--arch arm64 --arch x86_64"; fi
# shellcheck disable=SC2086 # ARCH_FLAGS is meant to split into separate arguments
swift build -c release $ARCH_FLAGS
# shellcheck disable=SC2086
BIN="$(swift build -c release $ARCH_FLAGS --show-bin-path)/IRelay"

APP="build/iRelay.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/IRelay"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>iRelay</string>
  <key>CFBundleDisplayName</key><string>iRelay</string>
  <key>CFBundleIdentifier</key><string>io.github.rens-dev.irelay</string>
  <key>CFBundleExecutable</key><string>IRelay</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>RelayServerURL</key><string>${SERVER_URL}</string>
  <key>NSDesktopFolderUsageDescription</key><string>iRelay lets Claude read and edit the files you sync from your Desktop.</string>
  <key>NSDocumentsFolderUsageDescription</key><string>iRelay lets Claude read and edit the files you sync from Documents.</string>
</dict>
</plist>
PLIST

# Ad-hoc signature: enough to run on this Mac. To give it to others, sign with a
# Developer ID and notarize instead (see README).
codesign --force --sign - --options runtime "$APP"
echo "Built: $APP"
