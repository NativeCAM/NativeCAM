#!/bin/zsh
# Builds NativeCAM.app (Apple silicon, release) into build/ and ad-hoc signs it.
#   scripts/build-app.sh          build
#   scripts/build-app.sh --open   build and launch
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --product NativeCAM
BIN="$(swift build -c release --arch arm64 --show-bin-path)"

APP="build/NativeCAM.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/NativeCAM" "$APP/Contents/MacOS/NativeCAM"
cp Resources/AppIcon.icns Resources/Credits.rtf LICENSE "$APP/Contents/Resources/"
# SwiftPM resource bundles, if any target has resources.
for b in "$BIN"/*.bundle(N); do cp -R "$b" "$APP/Contents/Resources/"; done

# The bundle's Info.plist, document types included (Tests/CAMCoreTests/InfoPlistTests.swift checks it).
cp Resources/Info.plist "$APP/Contents/Info.plist"

codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"
if [[ "${1:-}" == "--open" ]]; then open "$APP"; fi
