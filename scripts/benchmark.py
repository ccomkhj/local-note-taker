#!/usr/bin/env python3
"""Scores the app on real meetings from the AMI corpus (CC BY 4.0): how many words come out right, and how many of
those are given to the right person. Run on a Mac with Apple silicon, after scripts/build-app.sh:

    python3 scripts/benchmark.py --room       four office meetings, heard by one microphone on the table
    python3 scripts/benchmark.py              the same meetings through headsets, which is closer to a call
    python3 scripts/benchmark.py ES2004a      just that one
"""
import argparse, collections, difflib, glob, itertools, os, re, subprocess, time, urllib.request, wave, zipfile
import xml.etree.ElementTree as ET

BASE = "https://groups.inf.ed.ac.uk/ami"
APP = "build/Local Note Taker.app/Contents/MacOS/LocalNoteTaker"
p = argparse.ArgumentParser()
p.add_argument("meetings", nargs="*", default=["ES2004a", "IS1009a", "TS3003a", "EN2002a"])
p.add_argument("--minutes", type=float, default=10)
p.add_argument("--room", action="store_true")
p.add_argument("--cache", default="build/ami")
a = p.parse_args()
os.makedirs(a.cache, exist_ok=True)
totals = []


def get(url, path, waits=(0, 5, 15, 30, 60)):
    for wait in waits:
        if os.path.exists(path): return path
        time.sleep(wait)
        try:
            urllib.request.urlretrieve(url, path + ".part")
            os.rename(path + ".part", path)
        except OSError as e: print("  retrying:", e)
    raise SystemExit(f"could not download {url}")


# The same recordings on Hugging Face, several to a file, for when the university's server is down.
MIRROR = "https://huggingface.co/datasets/diarizers-community/ami/resolve/main/{}/test-{:05d}-of-00003.parquet"
MIRRORED = [["EN2002b", "TS3003a", "ES2004c", "ES2004b", "TS3003b", "IS1009a"], ["IS1009d", "IS1009b", "EN2002d", "TS3003c", "ES2004d"],
            ["TS3003d", "ES2004a", "EN2002c", "IS1009c", "EN2002a"]]


def audio(m):
    kind, folder = ("sdm", "Array1-01") if a.room else ("ihm", "Mix-Headset")
    path = f"{a.cache}/{m}-{kind}.wav"
    try: return get(f"{BASE}/AMICorpusMirror//amicorpus/{m}/audio/{m}.{folder}.wav", path, (0, 5))
    except SystemExit:
        n = next((i for i, names in enumerate(MIRRORED) if m in names), None)
        if n is None: raise
    try: import pyarrow.parquet as pq
    except ImportError: raise SystemExit("The university's server doesn't answer. Try later, or install pyarrow to use the copy on Hugging Face.")
    for r in pq.read_table(get(MIRROR.format(kind, n), f"{a.cache}/{kind}{n}.parquet"), columns=["audio"])["audio"].to_pylist():
        with open(f"{a.cache}/{r['path'].split('.')[0]}-{kind}.wav", "wb") as f: f.write(r["bytes"])
    return path


norm = lambda w: re.sub(r"[^a-z0-9]", "", w.lower())
notes = get(f"{BASE}/AMICorpusAnnotations/ami_public_manual_1.6.2.zip", f"{a.cache}/annotations.zip")
if not os.path.isdir(f"{a.cache}/words"): zipfile.ZipFile(notes).extractall(a.cache)

for m in a.meetings:
    full = audio(m)
    cut = f"{a.cache}/{m}-cut.wav"
    with wave.open(full) as r, wave.open(cut, "w") as w:
        w.setparams(r.getparams())
        w.writeframes(r.readframes(int(r.getframerate() * a.minutes * 60)))
    if os.environ.get("PREP"): subprocess.run([__import__("sys").executable, ".github/prep.py", os.environ["PREP"], cut], check=True) # experiment
    ref = []
    for f in sorted(glob.glob(f"{a.cache}/words/{m}.*.words.xml")):
        who = f.split(".")[-3]
        for e in ET.parse(f).getroot():
            if e.tag == "w" and e.get("starttime") and not e.get("punc") and norm(e.text or ""):
                t = float(e.get("starttime"))
                if t < a.minutes * 60: ref.append((t, norm(e.text), who))
    ref.sort()
    t0 = time.time()
    def app(f):
        o = subprocess.run([APP, "--transcribe", *([f, "-"] if a.room else ["-", f]), "en-US"], capture_output=True, text=True, env={**os.environ, "LNT_DEBUG": "1"})
        if o.returncode and not (os.environ.get("CHUNK") and o.returncode == 2): raise SystemExit(f"{m}: the app failed: {o.stdout[-500:]} {o.stderr[-2000:]}")
        return o.stdout
    if os.environ.get("CHUNK"): # experiment: every piece on its own
        out = ""
        with wave.open(cut) as r:
            while d := r.readframes(int(r.getframerate() * float(os.environ["CHUNK"]))):
                with wave.open(cut + ".piece.wav", "w") as w: w.setparams(r.getparams()); w.writeframes(d)
                out += app(cut + ".piece.wav") + "\n"
    else: out = app(cut)
    os.makedirs("build/logs", exist_ok=True)
    with open(f"build/logs/{m}{'-room' if a.room else ''}.md", "w") as f: f.write(out)
    took = time.time() - t0
    hyp, who = [], None
    for line in out.splitlines():
        s = re.match(r"\*\*(.+)\*\* [\d:]+ *$", line)
        if s: who = s[1]
        elif who: hyp += [(norm(w), who) for w in line.split() if norm(w)]
    blocks = difflib.SequenceMatcher(None, [r[1] for r in ref], [h[0] for h in hyp], autojunk=False).get_matching_blocks()
    pairs = collections.Counter((ref[b.a + i][2], hyp[b.b + i][1]) for b in blocks for i in range(b.size))
    R, H = sorted({r for r, _ in pairs}), sorted({h for _, h in pairs})
    pad = R + [None] * max(0, len(H) - len(R))
    best = max(sum(pairs[(r, h)] for r, h in zip(x, H)) for x in itertools.permutations(pad, len(H))) if len(pad) < 9 else 0
    n = sum(pairs.values())
    totals.append((len(ref), n, best))
    if len(totals) == 1: print("Recognizer:", "Apple's model for conversations" if "model: SpeechTranscriber" in out else "Apple's older dictation model; the better one isn't available on this Mac")
    print(f"{m}{' (room)' if a.room else ''}: {len({r[2] for r in ref})} people, found {len({h[1] for h in hyp})}; {len(ref)} words spoken, {len(hyp)} written, "
          f"{n / max(1, len(ref)):.0%} matched; right speaker {best / max(1, n):.1%}; {took:.0f} s for {a.minutes:.0f} min", flush=True)
    # Where words go missing: long runs that weren't matched point to lost audio, scattered ones to the recognizer.
    hit = {b.a + i for b in blocks for i in range(b.size)}
    runs = [list(g) for miss, g in itertools.groupby(range(len(ref)), lambda i: i not in hit) if miss]
    print("   longest gaps:", ", ".join(f"{ref[g[0]][0]:.0f} s: {len(g)} words" for g in sorted(runs, key=len)[-4:][::-1]), flush=True)

spoken, matched, right = (sum(t[i] for t in totals) for i in range(3))
print(f"\nAll together: {matched / max(1, spoken):.0%} of the words, {right / max(1, matched):.0%} of those under the right person.")
print("The notes themselves are in build/logs.")
