#!/bin/bash
# For throwaway CI machines, after ci-capture-test.sh has granted the permissions. Uses the app like a person would:
# shortcut, wait, stop, look for the note. Speech recognition itself is scripted, because these machines don't have it.
set -uo pipefail
[ "${CI:-}" = true ] || { echo "Only meant for CI."; exit 1; }
cd "$(dirname "$0")/.."
APP="$PWD/build/Local Note Taker.app"; SHOTS="$PWD/build/screenshots"; ID=com.localnotetaker.app
mkdir -p "$SHOTS" build/logs
swiftc -O scripts/ci-press.swift -o /tmp/press
# Some of GitHub's machines don't let scripts press keys, so grant that here, to whatever macOS holds responsible.
up=$$; who=(/tmp/press /usr/bin/osascript /bin/bash)
while [ "${up:-0}" -gt 1 ]; do p=$(ps -o comm= -p "$up"); [ "${p:0:1}" = / ] && who+=("$p"); up=$(ps -o ppid= -p "$up" | tr -d ' '); done
for w in "${who[@]}"; do for svc in kTCCServiceAccessibility kTCCServicePostEvent; do
  sudo sqlite3 "/Library/Application Support/com.apple.TCC/TCC.db" "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier,flags) VALUES('$svc','$w',1,2,3,1,'UNUSED',0);" || true
done; sqlite3 "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier_type,indirect_object_identifier,flags) VALUES('kTCCServiceAppleEvents','$w',1,2,3,1,0,'com.apple.systemevents',0);" || true; done
sudo killall tccd 2>/dev/null; killall tccd 2>/dev/null; sleep 1
if ! why=$(osascript -e 'tell application "System Events" to count windows of process "Finder"' 2>&1); then
  echo "asked for: ${who[*]}"; echo "::error::NOT TESTED, this machine doesn't allow scripted input: $why"; exit 1
fi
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
/tmp/press chord 40; sleep 0.3; shot 6-half; sleep 3; /tmp/press chord 17; sleep 2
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
osascript -e "tell application id \"$ID\" to quit" || true
sleep 3

# Killed after Stop, while the last words are still coming in: those that came must be there.
open --env LNT_LATE=60 "$APP" --args --scripted-speech
sleep 4; /tmp/press chord 40 17; sleep 8; /tmp/press chord 40 17; sleep 5
pkill -9 -x LocalNoteTaker; sleep 1
open "$APP" --args --scripted-speech
sleep 4
check "words that come after Stop are saved at once" "[ $(notes) = 5 ] && grep -q 'came late' \"$HOME/Meeting Notes/\"*.md"
osascript -e "tell application id \"$ID\" to quit" || true
sleep 3

# Quit while a recognizer never answers: it's given up on, and the note is finished without it.
open --env LNT_LATE=100000 --env LNT_PATIENCE=10 "$APP" --args --scripted-speech
sleep 4; /tmp/press chord 40 17; sleep 8; /tmp/press chord 40 17; sleep 1
osascript -e "tell application id \"$ID\" to quit" & sleep 4
shot 10-quitting
check "quitting waits for the note, and says so" "osascript -e 'tell application \"System Events\" to exists window \"Finishing the note\" of process \"LocalNoteTaker\"' | grep -q true"
sleep 25
check "a recognizer that hangs doesn't cost the note" "[ $(notes) = 6 ] && ! pgrep -x LocalNoteTaker >/dev/null"
pkill -x LocalNoteTaker # if that went wrong

# A call starts, and nobody has pressed anything.
rm -f /tmp/call; open "$APP" --args --scripted-speech --pretend-call /tmp/call
sleep 3; echo Zoom > /tmp/call; sleep 12
shot 7-offer
read -r X Y < <(osascript -e 'tell application "System Events" to tell window "Take notes?" of process "LocalNoteTaker"
  set {x, y} to position
  set {w, h} to size
  return "" & (x + w - 50) & " " & (y + h div 2)
end tell')
check "a call makes the app offer to take notes" "[ -n '${X:-}' ]"
[ -n "${X:-}" ] && /tmp/press click "$X" "$Y"
sleep 10
shot 8-accepted
check "one click takes them" "osascript -e 'tell application \"System Events\" to exists window \"Live transcript\" of process \"LocalNoteTaker\"' | grep -q true"
# The call ends and the others go quiet.
touch /tmp/quiet; kill $PLAYER 2>/dev/null; pkill afplay; rm /tmp/call
sleep 30; shot 9-call-over
sleep 25
check "the note ends by itself after the call" "ls \"$HOME/Meeting Notes/\" | grep -q 'Zoom call' && ! osascript -e 'tell application \"System Events\" to exists window \"Live transcript\" of process \"LocalNoteTaker\"' | grep -q true"
osascript -e "tell application id \"$ID\" to quit" || true
sleep 2
check "quits" "! pgrep -x LocalNoteTaker >/dev/null"
log show --last 3m --predicate 'subsystem == "com.localnotetaker.app"' --style compact > build/logs/e2e.log 2>&1
ls ~/Library/Logs/DiagnosticReports/ 2>/dev/null | grep -i LocalNote && cp ~/Library/Logs/DiagnosticReports/LocalNote* build/logs/
exit $bad
