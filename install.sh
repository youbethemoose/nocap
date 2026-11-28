#!/bin/bash
# Installs NoCap on this Mac: builds it from source, copies it to ~/Applications, and launches it.
# Building here (instead of downloading a ready-made app) means macOS never blocks it as an
# unidentified download.
set -euo pipefail
cd "$(dirname "$0")"

major=$(sw_vers -productVersion | cut -d. -f1)
if [ "$major" -lt 26 ]; then
    echo "NoCap needs macOS 26 or later (it uses Liquid Glass). This Mac runs $(sw_vers -productVersion)."
    exit 1
fi

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swiftc >/dev/null 2>&1; then
    echo "NoCap needs Apple's Command Line Tools to build. Starting their installer now."
    echo "When it finishes, run ./install.sh again."
    xcode-select --install || true
    exit 1
fi

./build.sh install

cat <<'EOF'

NoCap is running and will start at login. Two things to do once on this Mac:

  1. If macOS asks to let NoCap access a folder, click Allow.
  2. Send screenshots to their own folder: press Shift-Command-5, click Options,
     choose "Other Location...", and pick (or create) Documents/Screenshots.
     NoCap follows whatever folder you choose there.

To stop it starting at login, right-click its tab in the bottom-left corner and
untick "Open at Login".
EOF
