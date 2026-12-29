#!/bin/bash
# Builds Local Note Taker, puts it in Applications and opens it. Run it again to update.
set -euo pipefail
cd "$(dirname "$0")"
fail() { echo "✗ $1" >&2; exit 1; }
[ "$(uname)" = Darwin ] || fail "This is a Mac app."
[ "$(sw_vers -productVersion | cut -d. -f1)" -ge 15 ] || fail "Needs macOS 15 or later; this Mac has $(sw_vers -productVersion)."
[ "$(uname -m)" = arm64 ] || fail "Needs a Mac with Apple silicon: the speech models are too slow on Intel."
xcode-select -p >/dev/null 2>&1 || { xcode-select --install || true; fail "Finish installing the Command Line Tools in the window that just opened, then run this again."; }

xcrun --find swift >/dev/null 2>&1 || fail "Swift isn't set up. Open Xcode once, or run: xcode-select --install"
V=$(swift --version 2>/dev/null | sed -n 's/.*Swift version \([0-9]*\)\.\([0-9]*\).*/\1 \2/p' | head -1)
[ "$(echo "$V" | awk '{print ($1 * 100 + $2 >= 601)}')" = 1 ] || fail "Xcode or its Command Line Tools are too old. Update them in System Settings > General > Software Update, then run this again."

echo "Building… (about two minutes)"
swift package clean # updating on top of an old build has hung the compiler
scripts/build-app.sh

ID=com.localnotetaker.app
DEST="/Applications"
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
osascript -e "if application id \"$ID\" is running then tell application id \"$ID\" to quit" >/dev/null 2>&1 || true
for i in $(seq 600); do # it finishes the note it's working on first
    pgrep -x LocalNoteTaker >/dev/null || break
    [ "$i" != 10 ] || echo "Waiting for Local Note Taker to finish a note and quit…"
    [ "$i" != 600 ] || fail "Local Note Taker is still running. Quit it, then run this again."
    sleep 1
done
if [ -d "$DEST/Local Note Taker.app" ] && codesign -dv "build/Local Note Taker.app" 2>&1 | grep -q 'Signature=adhoc'; then
    # Unsigned builds look like a different app each time, and the old permissions would sit there switched on but dead.
    tccutil reset Microphone $ID >/dev/null 2>&1 || true
    tccutil reset AudioCapture $ID >/dev/null 2>&1 || true
fi
rm -rf "$DEST/Local Note Taker.app"
cp -R "build/Local Note Taker.app" "$DEST/"
open "$DEST/Local Note Taker.app"
echo "✓ Installed in $DEST. Look for the waveform in the menu bar."
