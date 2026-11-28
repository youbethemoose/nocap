#!/bin/bash
# Builds NoCap.app outside iCloud (codesign dislikes iCloud's file attributes).
#   ./build.sh            build only, prints the path of the built app
#   ./build.sh install    build, copy to ~/Applications, and launch
set -euo pipefail
cd "$(dirname "$0")"

BUILD="${TMPDIR:-/tmp}/nocap-build"
APP="$BUILD/NoCap.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -o "$APP/Contents/MacOS/NoCap" main.swift
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"
echo "Built $APP"

if [ "${1:-}" = "install" ]; then
    DEST="$HOME/Applications/NoCap.app"
    pkill -x NoCap 2>/dev/null && sleep 1 || true
    mkdir -p "$HOME/Applications"
    rm -rf "$DEST"
    cp -R "$APP" "$DEST"
    open "$DEST"
    echo "Installed and launched $DEST"
fi
