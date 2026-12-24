#!/bin/bash
# Runs a small synthesized call through Apple's recognizer and the whole pipeline. Needs Apple silicon.
set -uo pipefail
cd "$(dirname "$0")/.."
BIN="build/Local Note Taker.app/Contents/MacOS/LocalNoteTaker"
T=$(mktemp -d); mkdir -p build/logs
cat > "$T/make.py" <<'P'
import subprocess, sys, wave, array
d = sys.argv[1]; R = 16000
# track, voice, text; each line starts half a second after the previous one ends
S = [("sys","Samantha","Good morning everybody. Let's start with the release. The import is still slow for large files."),
     ("mic","Karen","I looked at it yesterday. It reads the whole file twice, so that is an easy win."),
     ("sys","Daniel","Can we get that in before Thursday? The customer in Hamburg asked again this morning."),
     ("mic","Karen","Thursday works for me. I will open the pull request this afternoon."),
     ("sys","Samantha","Perfect. Then the only open point is the documentation. I can take that this week."),
     ("sys","Daniel","I will send you the list of settings right after this call, and we can talk about it on Friday.")]
def say(v, t):
    subprocess.run(["say", "-v", v, "-o", f"{d}/x.wav", "--data-format=LEI16@16000", t], check=True)
    w = wave.open(f"{d}/x.wav"); return array.array("h", w.readframes(w.getnframes()))
T = {"mic": array.array("h"), "sys": array.array("h")}; now = R // 2
for k, v, t in S:
    x = say(v, t); T[k].extend([0] * (now - len(T[k]))); T[k].extend(x); now += len(x) + R // 2
for k, x in T.items():
    x.extend([0] * (now + R - len(x)))
echo = array.array("h", T["mic"])     # the same call through loudspeakers: others leak into the microphone
for i in range(3200, len(echo)): echo[i] = max(-32768, min(32767, echo[i] + T["sys"][i - 3200] // 4))
for n, x in [("mic", T["mic"]), ("sys", T["sys"]), ("echo", echo)]:
    w = wave.open(f"{d}/{n}.wav", "w"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(R); w.writeframes(x.tobytes()); w.close()
P
python3 "$T/make.py" "$T"
bad=0
for m in mic echo; do
  echo "=== $m"
  LNT_DEBUG=1 "$BIN" --transcribe "$T/$m.wav" "$T/sys.wav" en-US 2>&1 | tee "build/logs/speech-$m.txt"
  [ "${PIPESTATUS[0]}" = 0 ] || bad=1
done
check() { for w in "${@:2}"; do grep -qi "$w" "$1" || { echo "✗ \"$w\" is missing"; bad=1; }; done; }
ALL=("start with the release" "whole file" "Hamburg" "Thursday works" "documentation" "on Friday")
check build/logs/speech-mic.txt "${ALL[@]}"; check build/logs/speech-echo.txt "${ALL[@]}"
echo "=== recognizer breaks off after 9 s; must read like the first one"
LNT_BREAK_AFTER=9 "$BIN" --transcribe "$T/mic.wav" "$T/sys.wav" en-US 2>&1 | tee build/logs/speech-break.txt; check build/logs/speech-break.txt "${ALL[@]}"
echo "=== the same while recording"
LNT_PACE=2 LNT_BREAK_AFTER=9 "$BIN" --transcribe "$T/mic.wav" "$T/sys.wav" en-US 2>&1 | tee build/logs/speech-break2.txt; check build/logs/speech-break2.txt "${ALL[@]}"
echo "=== ninety seconds of silence before anybody speaks"
python3 - "$T" <<'P'
import sys, wave
for n in ("mic", "sys"):
    r = wave.open(f"{sys.argv[1]}/{n}.wav"); w = wave.open(f"{sys.argv[1]}/late-{n}.wav", "w"); w.setparams(r.getparams())
    w.writeframes(bytes(2 * 90 * 16000) + r.readframes(r.getnframes())); w.close()
P
"$BIN" --transcribe "$T/late-mic.wav" "$T/late-sys.wav" en-US 2>&1 | tee build/logs/speech-late.txt; check build/logs/speech-late.txt "${ALL[@]}"
echo "=== languages"
say -v Samantha -o "$T/en.wav" --data-format=LEI16@16000 "Good morning everybody. Let's start with the release, and then talk about the customer."
say -v Anna -o "$T/de.wav" --data-format=LEI16@16000 "Guten Morgen zusammen. Fangen wir mit dem neuen Release an und reden dann über den Kunden."
say -v Yuna -o "$T/ko.wav" --data-format=LEI16@16000 "안녕하세요 여러분. 먼저 이번 출시에 대해 이야기하고 그 다음에 고객에 대해 이야기합시다."
for l in en de ko; do echo "$l:"; "$BIN" --which-language "$T/$l.wav" en-US de-DE ko-KR 2>&1; done | tee build/logs/languages.txt
BEGAN=$SECONDS
echo "=== a German call on a Mac that usually hears English"
say -v Anna -o "$T/de2.wav" --data-format=LEI16@16000 "Guten Morgen zusammen. Fangen wir mit dem neuen Release an und reden dann über den Kunden in Hamburg. Der Import ist für große Dateien immer noch zu langsam, und die Dokumentation fehlt auch noch. Ich kümmere mich diese Woche darum und schicke euch am Freitag eine Zusammenfassung."
"$BIN" --transcribe - "$T/de2.wav" en-US,de-DE,ko-KR 2>&1 | tee build/logs/speech-german.txt; check build/logs/speech-german.txt "Guten Morgen" "Dokumentation" "Freitag"
LNT_PACE=2 "$BIN" --transcribe - "$T/de2.wav" en-US,de-DE 2>&1 | tee build/logs/speech-german2.txt; check build/logs/speech-german2.txt "Guten Morgen" "Dokumentation" "Freitag"
grep -qiw "good\|and" build/logs/speech-german2.txt && { echo "✗ leftovers of the wrong language"; bad=1; }
if [ "${CI:-}" = true ]; then # needs the permissions from ci-capture-test.sh
  echo "=== everything together: the real app, live sound, Apple's recognizer, a saved note"
  defaults write com.localnotetaker.app didSetUp -bool true
  SHOTS="$PWD/build/screenshots"; mkdir -p "$SHOTS"; rm -rf "$HOME/Meeting Notes"
  # A stand-in for Claude Code, found like the real one on most Macs: only through the shell's start-up file.
  mkdir -p "$T/odd place"; echo "export PATH=\"$T/odd place:\$PATH\""  | tee -a "$HOME/.zshrc" >> "$HOME/.bash_profile"
  echo "login shell: $(dscl . -read "/Users/$USER" UserShell), \$SHELL: $SHELL"
  for s in zsh bash; do echo "$s finds $(env -i HOME="$HOME" USER="$USER" PATH=/usr/bin:/bin "/bin/$s" -l -i -c 'command -v claude' </dev/null 2>/dev/null | tail -1)"; done
  cat > "$T/odd place/claude" <<'P'
#!/bin/bash
[ "$*" = "-p --tools  --strict-mcp-config" ] || { echo "wrong arguments: $*"; exit 1; }
IN=$(cat); sleep 1
printf '# Release and documentation\n\nWritten by a stand-in from %s lines.\n\n## To do\n- [ ] **Speaker 1**: the documentation\n' "$(grep -c . <<< "$IN")"
grep -q "two minutes" <<< "$IN" && grep -q "Hamburg" <<< "$IN" && echo && echo "Template and transcript arrived."
P
  chmod +x "$T/odd place/claude"
  defaults write com.localnotetaker.app reportWhenDone -bool true
  LONG=$(python3 -c "import wave,sys; w=wave.open(sys.argv[1]); print(w.getnframes()//w.getframerate()+1)" "$T/sys.wav")
  open -n "$PWD/build/Local Note Taker.app" --args --take-note $((LONG + 7))
  sleep 5; afplay "$T/sys.wav" & sleep $((LONG - 6)); screencapture -x "$SHOTS/live-real.png"; wait
  for _ in $(seq 60); do ls "$HOME/Meeting Notes/"*.md >/dev/null 2>&1 && ! pgrep -x afplay >/dev/null && break; sleep 0.5; done
  sleep 5.5; screencapture -x "$SHOTS/note-real.png"
  for _ in $(seq 60); do pgrep -x LocalNoteTaker >/dev/null || break; sleep 0.5; done
  pgrep -x LocalNoteTaker >/dev/null && { echo "✗ the app didn't quit"; bad=1; pkill -x LocalNoteTaker; }
  REPORT=$(ls "$HOME/Meeting Notes/"*"Release and documentation - Report.md"); cat "$REPORT"
  check "$REPORT" "Template and transcript arrived"
  cat "$HOME/Meeting Notes/"*documentation.md | tee build/logs/speech-live.txt
  check build/logs/speech-live.txt "start with the release" "Hamburg" "documentation" "on Friday" "Speaker 1" "Speaker 2"
  log show --last $((SECONDS - BEGAN))s --predicate 'subsystem == "com.localnotetaker.app"' --style compact 2>&1 | tee build/logs/speech-live.log | tail -15
  if [ "${REPEAT:-}" = true ]; then # temporary: how often does the end get lost?
    defaults write com.localnotetaker.app reportWhenDone -bool false
    for i in 1 2 3 4 5 6 7 8; do
      rm -rf "$HOME/Meeting Notes"; B2=$SECONDS
      open -n "$PWD/build/Local Note Taker.app" --args --take-note $((LONG + 7)); sleep 5; afplay "$T/sys.wav"
      for _ in $(seq 120); do pgrep -x LocalNoteTaker >/dev/null || break; sleep 0.5; done
      echo "round $i: $(grep -v '^$' "$HOME/Meeting Notes/"*.md | tail -1)"
      log show --last $((SECONDS - B2))s --predicate 'subsystem == "com.localnotetaker.app"' --style compact 2>&1 | grep -E "sound until|hangs|no audio|finish" | cut -c1-220
    done
  fi
  grep "recognizer hangs" build/logs/speech-live.log && { echo "✗ stopping takes too long"; bad=1; } # a track without any sound
fi
exit $bad
