#!/bin/sh
# Builds Lean.app next to this script. Usage: ./build.sh && open Lean.app
set -e
cd "$(dirname "$0")"
# Page scripts and default keys live in shared/ (one copy for every port); compile them into Swift.
python3 scripts/gen-shared.py
# The default SwiftPM build system fails with Command Line Tools only on some macOS
# versions ("Could not initialize build system"); the native one works there.
if [ -n "$LEAN_UNIVERSAL" ]; then
    # One binary for Apple silicon and Intel. Needs Xcode; the release workflow sets this.
    swift build -c release --arch arm64 --arch x86_64
    BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Lean"
else
    swift build -c release 2>/dev/null || swift build -c release --build-system native
    BIN=.build/release/Lean
fi
# Version: v0.<number of commits>, so it rises with every push and is the same on every Mac.
# A "+" marks a build that contains uncommitted changes. Only what goes into the app counts: a new
# benchmark result or Python's cache does not change it.
# 37 commits were made before this repository started; counting goes on from there.
COUNT=$(( $(git rev-list --count HEAD 2>/dev/null || echo 0) + 37 ))
NUMBER=$(printf '0.%03d' "$COUNT")
VERSION="v$NUMBER"
# Builds between two commits would all look the same, so those also carry the time of the build.
APP_FILES="Sources shared Resources Package.swift build.sh scripts/gen-shared.py"
[ -n "$(git status --porcelain -- $APP_FILES 2>/dev/null)" ] && VERSION="$VERSION+ $(date +%H:%M)"
APP=Lean.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/Lean"
# SwiftPM marks the binary as built with the SDK of the oldest macOS Lean runs on (13.0), and
# WebKit then hides newer features from pages: without popovers, Jira's tooltips end up behind its
# header. 14.0 is the lowest SDK that turns popovers on. 26 and up would also change the look of
# Lean's own windows. Lean still runs on macOS 13. The app is signed again below.
vtool -set-build-version macos 13.0 14.0 -replace -output "$APP/Contents/MacOS/Lean" "$APP/Contents/MacOS/Lean" 2>/dev/null
mkdir -p "$APP/Contents/Resources"
cp Resources/Lean.icns "$APP/Contents/Resources/Lean.icns"   # drawn by scripts/make-icon.sh
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Lean</string>
    <key>CFBundleIdentifier</key><string>local.lean.browser</string>
    <key>CFBundleExecutable</key><string>Lean</string>
    <key>CFBundleIconFile</key><string>Lean</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$NUMBER</string>
    <key>CFBundleVersion</key><string>$COUNT</string>
    <key>LeanVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSCameraUsageDescription</key><string>A website you allow, such as a video call, uses the camera.</string>
    <key>NSMicrophoneUsageDescription</key><string>A website you allow, such as a video call, uses the microphone.</string>
    <key>CFBundleURLTypes</key>
    <array><dict>
        <key>CFBundleURLName</key><string>Web address</string>
        <key>CFBundleTypeRole</key><string>Viewer</string>
        <key>CFBundleURLSchemes</key><array><string>http</string><string>https</string></array>
    </dict></array>
    <key>CFBundleDocumentTypes</key>
    <array><dict>
        <key>CFBundleTypeName</key><string>HTML document</string>
        <key>CFBundleTypeRole</key><string>Viewer</string>
        <key>LSHandlerRank</key><string>Alternate</string>
        <key>LSItemContentTypes</key><array><string>public.html</string></array>
    </dict></array>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsArbitraryLoads</key><true/></dict>
</dict>
</plist>
PLIST
codesign --force --sign - "$APP" >/dev/null 2>&1 || true
echo "Built $APP $VERSION"
