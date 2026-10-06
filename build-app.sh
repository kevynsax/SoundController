#!/bin/bash
# Builds SoundController.app from the Swift package.
# Usage:
#   ./build-app.sh         build the .app, then package it as a .dmg to share
#   ./build-app.sh --run   build the .app and launch it (no .dmg)
#
# Day-to-day development happens in Xcode (open Package.swift, scheme
# "SoundController", Cmd+R). This script is for producing a standalone .app
# bundle you can keep in /Applications or send to someone.
set -euo pipefail
cd "$(dirname "$0")"

echo "==> Building (release)..."
swift build -c release --product SoundController
swift build -c release --product SoundControllerANCHelper
swift build -c release --product SoundControllerSonyHelper
swift build -c release --product SoundControllerBoseHelper

echo "==> Building avbypass.dylib..."
mkdir -p build
clang -O2 -dynamiclib \
    -o "build/avbypass.dylib" \
    "Sources/SoundControllerANC/bypass.c" \
    -framework CoreFoundation -framework Security
codesign --force --sign - "build/avbypass.dylib"

APP="build/SoundController.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

cp ".build/release/SoundController" "$APP/Contents/MacOS/SoundController"
cp ".build/release/SoundControllerANCHelper" "$APP/Contents/MacOS/SoundControllerANCHelper"
cp ".build/release/SoundControllerSonyHelper" "$APP/Contents/MacOS/SoundControllerSonyHelper"
cp ".build/release/SoundControllerBoseHelper" "$APP/Contents/MacOS/SoundControllerBoseHelper"
cp "build/avbypass.dylib" "$APP/Contents/MacOS/avbypass.dylib"
cp "Resources/Info.plist" "$APP/Contents/Info.plist"
cp "Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "==> Codesigning (ad-hoc)..."
codesign --force --sign - "$APP/Contents/MacOS/avbypass.dylib"
codesign --force --sign - "$APP/Contents/MacOS/SoundControllerANCHelper"
codesign --force --sign - "$APP/Contents/MacOS/SoundControllerSonyHelper"
codesign --force --sign - "$APP/Contents/MacOS/SoundControllerBoseHelper"
codesign --force --sign - "$APP/Contents/MacOS/SoundController"
codesign --force --deep --sign - "$APP"
xattr -cr "$APP" 2>/dev/null || true

echo "==> Done: $APP"

if [[ "${1:-}" == "--run" ]]; then
    killall SoundController 2>/dev/null || true
    sleep 0.5

    # Always launch through LaunchServices. Starting Contents/MacOS/SoundController
    # directly makes the terminal the TCC-responsible process, so macOS looks for
    # NSAudioCaptureUsageDescription on the terminal and denies process-tap access.
    open -n "$APP"
    sleep 1
    if ! pgrep -x SoundController >/dev/null 2>&1; then
        echo "SoundController did not launch." >&2
        exit 1
    fi
else
    # No --run: package the app into a styled, shareable .dmg with a
    # background image, large icons, and a drag-to-Applications layout.
    echo "==> Creating DMG..."
    # hdiutil still works on macOS 26 but prints "deprecated" warnings;
    # this wrapper hides only those lines, keeping any real errors.
    hd() { hdiutil "$@" 2> >(grep -vi 'deprecated' >&2 || true); }
    VOL="Sound Controller"
    STAGE="build/dmg-stage"
    RW="build/rw.dmg"
    DMG="build/SoundController.dmg"
    rm -rf "$STAGE" "$RW" "$DMG"

    # 1. Stage contents: the app, an Applications shortcut, hidden background.
    mkdir -p "$STAGE/.background"
    cp -R "$APP" "$STAGE/"
    ln -s /Applications "$STAGE/Applications"
    cp "Resources/dmg-background.png" "$STAGE/.background/background.png"

    # Prevent .fseventsd from being created dynamically and hide both folders
    mkdir -p "$STAGE/.fseventsd"
    touch "$STAGE/.fseventsd/no_log"

    # Detach any ghost volumes first to avoid Finder AppleScript confusion
    hdiutil detach "/Volumes/$VOL" -force 2>/dev/null || true

    # 2. Read-write DMG we can arrange, then mount it.
    hd create -volname "$VOL" -srcfolder "$STAGE" \
        -fs HFS+ -format UDRW -ov "$RW" >/dev/null
    
    MOUNT_INFO=$(hd attach -readwrite -noverify -noautoopen "$RW" | grep Apple_HFS)
    DEVICE=$(echo "$MOUNT_INFO" | awk '{print $1}')
    MOUNT_POINT=$(echo "$MOUNT_INFO" | awk -F'\t' '{print $3}' | xargs)
    sleep 2

    # Hide internal folders on the actual mounted volume!
    chflags hidden "$MOUNT_POINT/.background" || true
    chflags hidden "$MOUNT_POINT/.fseventsd" || true
    chflags hidden "$MOUNT_POINT/.Trashes" || true

    # 3. Tell Finder how to display the window (icon view, size, positions).
    osascript <<EOF
tell application "Finder"
    tell disk "$VOL"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {100, 100, 760, 560}
        set theViewOptions to the icon view options of container window
        set arrangement of theViewOptions to not arranged
        set icon size of theViewOptions to 128
        set background picture of theViewOptions to file ".background:background.png"
        set position of item "SoundController.app" of container window to {170, 230}
        set position of item "Applications" of container window to {490, 230}
        
        -- Position the hidden .background folder harmlessly at the bottom so it doesn't overlap text if "Show Hidden Files" is on
        try
            set position of item ".background" of container window to {330, 380}
        end try
        
        update without registering applications
        delay 2
        close
    end tell
end tell
EOF

    # 4. Detach, then convert to a compressed read-only DMG.
    sync
    rm -rf "$MOUNT_POINT/.fseventsd" "$MOUNT_POINT/.Trashes" 2>/dev/null || true
    hd detach "$DEVICE" >/dev/null
    hd convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
    rm -rf "$STAGE" "$RW"
    echo "==> Done: $DMG"
fi
