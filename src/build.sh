#!/bin/zsh
set -euo pipefail
cd -- "${0:A:h}"
APP="../build/B站小窗.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc main.swift -O -target arm64-apple-macosx13.0 -framework AppKit -framework WebKit -framework CoreGraphics -o "$APP/Contents/MacOS/BiliQuiet"
cp Info.plist "$APP/Contents/Info.plist"
cp player.js AppIcon.icns "$APP/Contents/Resources/"
codesign --force --sign - "$APP"
