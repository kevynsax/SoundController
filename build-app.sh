#!/bin/bash
# Builds SoundTarget.app from the Swift package.
# Usage: ./build-app.sh [--run]
#
# Day-to-day development happens in Xcode (open Package.swift, scheme
# "SoundTarget", Cmd+R). This script is for producing a standalone .app
# bundle you can keep in /Applications.
set -euo pipefail
cd "$(dirname "$0")"

echo "==> Building (release)..."
swift build -c release

APP="build/SoundTarget.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp ".build/release/SoundTarget" "$APP/Contents/MacOS/SoundTarget"
cp "Resources/Info.plist" "$APP/Contents/Info.plist"
cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "==> Codesigning (ad-hoc)..."
codesign --force --deep --sign - "$APP"

echo "==> Done: $APP"
if [[ "${1:-}" == "--run" ]]; then
    # Quit any running copy first: 'open' won't replace a live instance,
    # which leads to two identical menu bar icons and stale-build confusion.
    killall SoundTarget 2>/dev/null || true
    sleep 0.5
    open "$APP"
fi
