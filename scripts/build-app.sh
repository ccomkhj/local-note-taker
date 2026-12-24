#!/bin/bash
# Builds "build/Local Note Taker.app". Needs Xcode 26 or its Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product LocalNoteTaker
APP="build/Local Note Taker.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/LocalNoteTaker" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns Resources/VoiceModel.bin "Resources/Report template.md" "$APP/Contents/Resources/"

# With a developer certificate macOS remembers the app's permissions across updates. Without one ("-") it asks again
# after each rebuild.
ID="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | grep -E 'Developer ID Application|Apple Development' | head -1 | awk '{print $2}' || true)}"
codesign --force --options runtime --entitlements Resources/App.entitlements --sign "${ID:--}" "$APP"
echo "Built $APP"
