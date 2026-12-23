#!/bin/bash
# For throwaway CI machines only: grants the app its two permissions directly (possible because system integrity
# protection is off there), plays speech, and checks that the app hears it.
set -uo pipefail
[ "${CI:-}" = true ] || { echo "Only meant for CI."; exit 1; }
cd "$(dirname "$0")/.."
APP="$PWD/build/Local Note Taker.app"
mkdir -p build/logs
for db in "$HOME/Library/Application Support/com.apple.TCC/TCC.db" "/Library/Application Support/com.apple.TCC/TCC.db"; do
  for svc in kTCCServiceMicrophone kTCCServiceAudioCapture kTCCServiceScreenCapture; do
    sudo sqlite3 "$db" "INSERT OR REPLACE INTO access (service,client,client_type,auth_value,auth_reason,auth_version,indirect_object_identifier,flags) VALUES('$svc','com.localnotetaker.app',0,2,3,1,'UNUSED',0);" || true
  done
done
killall tccd 2>/dev/null; sudo killall tccd 2>/dev/null; sleep 1
say -o /tmp/speech.aiff "The quick brown fox jumps over the lazy dog. She sells sea shells by the sea shore. How much wood would a woodchuck chuck."
(for i in 1 2 3 4; do afplay /tmp/speech.aiff; done) &
# Through LaunchServices, so that permissions are judged for the app and not for the terminal.
open -W -n "$APP" --stdout build/logs/capture.txt --stderr build/logs/capture-err.txt --args --capture-test 5
cat build/logs/capture.txt; tail -20 build/logs/capture-err.txt
log show --last 2m --predicate 'subsystem == "com.localnotetaker.app"' --style compact > build/logs/app.log 2>&1; tail -20 build/logs/app.log
grep -q "^system: .*peak 0\.[0-9]*[1-9]" build/logs/capture.txt && ! grep -q "^system: .*peak 0.0000" build/logs/capture.txt
