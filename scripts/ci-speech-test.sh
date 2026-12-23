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
echo "=== recognizer breaks off after 9 s; must read like the first one"
LNT_BREAK_AFTER=9 "$BIN" --transcribe "$T/mic.wav" "$T/sys.wav" en-US 2>&1 | tee build/logs/speech-break.txt
grep -qi "thursday works" build/logs/speech-break.txt && grep -qi "documentation" build/logs/speech-break.txt || { echo "words lost after a failure"; bad=1; }
echo "=== languages"
say -v Samantha -o "$T/en.wav" --data-format=LEI16@16000 "Good morning everybody. Let's start with the release, and then talk about the customer."
say -v Anna -o "$T/de.wav" --data-format=LEI16@16000 "Guten Morgen zusammen. Fangen wir mit dem neuen Release an und reden dann über den Kunden."
say -v Yuna -o "$T/ko.wav" --data-format=LEI16@16000 "안녕하세요 여러분. 먼저 이번 출시에 대해 이야기하고 그 다음에 고객에 대해 이야기합시다."
for l in en de ko; do echo "$l:"; "$BIN" --which-language "$T/$l.wav" en-US de-DE ko-KR 2>&1; done | tee build/logs/languages.txt
exit $bad
