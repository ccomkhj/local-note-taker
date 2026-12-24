#!/bin/bash
# For throwaway CI machines, after ci-capture-test.sh has granted the permissions. Uses the app like a person would:
# shortcut, wait, stop, look for the note. Speech recognition itself is scripted, because these machines don't have it.
set -uo pipefail
[ "${CI:-}" = true ] || { echo "Only meant for CI."; exit 1; }
cd "$(dirname "$0")/.."
APP="$PWD/build/Local Note Taker.app"; SHOTS="$PWD/build/screenshots"; ID=com.localnotetaker.app
mkdir -p "$SHOTS" build/logs
# Some of GitHub's machines don't let scripts press keys or take pictures. Nothing can be learned about the app there.
if ! osascript -e 'tell application "System Events" to get name of first window of process "Finder"' 2>&1 | grep -vq "assistive"; then
  echo "::warning::NOT TESTED: this machine doesn't allow scripted input"; exit 0
fi
swiftc -O scripts/ci-press.swift -o /tmp/press
shot() { screencapture -x "$SHOTS/e2e-$1.png"; }
notes() { ls "$HOME/Meeting Notes" 2>/dev/null | wc -l | tr -d ' '; }
bad=0
check() { if eval "$2"; then echo "✓ $1"; else echo "✗ $1"; bad=1; fi; }

defaults write $ID didSetUp -bool true
defaults write $ID myName Me
[ -f /tmp/speech.aiff ] || say -o /tmp/speech.aiff "The quick brown fox jumps over the lazy dog. She sells sea shells by the sea shore."
open "$APP" --args --scripted-speech
sleep 5
shot 1-idle
check "running" "pgrep -x LocalNoteTaker >/dev/null"
(while [ ! -f /tmp/quiet ]; do afplay /tmp/speech.aiff; done) & PLAYER=$!

/tmp/press chord 40 17
sleep 12
shot 2-recording
check "the live transcript shows" "osascript -e 'tell application \"System Events\" to exists window \"Live transcript\" of process \"LocalNoteTaker\"' | grep -q true"
/tmp/press chord 40 17
sleep 4
shot 3-stopped
check "the shortcut starts and stops, and a note is saved" "[ $(notes) = 1 ]"
cat "$HOME/Meeting Notes/"*.md | head -20
check "others were heard" "grep -q 'Speaker 1' \"$HOME/Meeting Notes/\"*.md"

# Pressing only the first key must do nothing.
/tmp/press chord 40; sleep 3; /tmp/press chord 17; sleep 2
check "half a shortcut does nothing" "! osascript -e 'tell application \"System Events\" to exists window \"Live transcript\" of process \"LocalNoteTaker\"' | grep -q true"

/tmp/press chord 40 17
sleep 6
# The button sits in the panel's top right corner.
read -r X Y < <(osascript -e 'tell application "System Events" to tell window "Live transcript" of process "LocalNoteTaker"
  set {x, y} to position
  set {w, h} to size
  return "" & (x + w - 45) & " " & (y + 19)
end tell')
echo "stop button at $X $Y"
/tmp/press click "$X" "$Y"
sleep 4
shot 4-clicked-stop
check "the Stop button works" "[ $(notes) = 2 ]"

# Letting go of the modifiers before the second key.
/tmp/press early 40 17
sleep 6
check "the second key counts without the modifiers" "osascript -e 'tell application \"System Events\" to exists window \"Live transcript\" of process \"LocalNoteTaker\"' | grep -q true"
shot 5-early
/tmp/press early 40 17
sleep 4
check "and stops again" "[ $(notes) = 3 ]"

# Killed mid-recording: the note must survive.
/tmp/press chord 40 17
sleep 15
pkill -9 -x LocalNoteTaker; sleep 1
open "$APP" --args --scripted-speech
sleep 4
check "a crash doesn't lose the note" "[ $(notes) = 4 ]"
touch /tmp/quiet; kill $PLAYER 2>/dev/null
osascript -e "tell application id \"$ID\" to quit" || true
sleep 2
check "quits" "! pgrep -x LocalNoteTaker >/dev/null"
log show --last 3m --predicate 'subsystem == "com.localnotetaker.app"' --style compact > build/logs/e2e.log 2>&1
ls ~/Library/Logs/DiagnosticReports/ 2>/dev/null | grep -i LocalNote && cp ~/Library/Logs/DiagnosticReports/LocalNote* build/logs/
exit $bad
