#!/bin/bash
# Builds "build/Local Note Taker.app". Needs Swift 6.1 (Xcode 16.3 or its Command Line Tools) or later.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product LocalNoteTaker
APP="build/Local Note Taker.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$(swift build -c release --show-bin-path)/LocalNoteTaker" "$APP/Contents/MacOS/"
cp -R "$(swift build -c release --show-bin-path)/CTranscribe.framework" "$APP/Contents/Frameworks/"
for f in .build/artifacts/*/CTranscribe/TranscribeCpp.xcframework/LICENSE*; do cp "$f" "$APP/Contents/Resources/transcribe.cpp-$(basename "$f").txt"; done
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns Resources/VoiceModel.bin "Resources/Report template.md" "$APP/Contents/Resources/"

# With a developer certificate macOS remembers the app's permissions across updates. Without one ("-") it asks again
# after each rebuild. SIGN_OPTIONS is for scripts/release.sh.
ID="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | grep -E 'Developer ID Application|Apple Development' | head -1 | awk '{print $2}' || true)}"
codesign --force ${SIGN_OPTIONS:-} --options runtime --sign "${ID:--}" "$APP/Contents/Frameworks/CTranscribe.framework"
RIGHTS=build/App.entitlements
cp Resources/App.entitlements "$RIGHTS"
# Without a certificate, macOS can't tell that app and speech engine come from the same place and won't load the engine.
[ -n "${ID#-}" ] || /usr/libexec/PlistBuddy -c "Add :com.apple.security.cs.disable-library-validation bool true" "$RIGHTS"
codesign --force ${SIGN_OPTIONS:-} --options runtime --entitlements "$RIGHTS" --sign "${ID:--}" "$APP"
echo "Built $APP"
