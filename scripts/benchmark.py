#!/usr/bin/env python3
"""Scores the app on real meetings from the AMI corpus (CC BY 4.0): how many words come out right, and how many of
those are given to the right person. Run on a Mac with Apple silicon, after scripts/build-app.sh:

    scripts/benchmark.py ES2004a IS1009a TS3003a --minutes 10
"""
import argparse, collections, difflib, glob, itertools, os, re, subprocess, time, urllib.request, wave, zipfile
import xml.etree.ElementTree as ET

BASE = "https://groups.inf.ed.ac.uk/ami"
APP = "build/Local Note Taker.app/Contents/MacOS/LocalNoteTaker"
p = argparse.ArgumentParser()
p.add_argument("meetings", nargs="+")
p.add_argument("--minutes", type=float, default=10)
p.add_argument("--cache", default="build/ami")
a = p.parse_args()
os.makedirs(a.cache, exist_ok=True)


def get(url, path):
    for wait in (0, 5, 15, 30, 60):
        if os.path.exists(path): return path
        time.sleep(wait)
        try:
            urllib.request.urlretrieve(url, path + ".part")
            os.rename(path + ".part", path)
        except OSError as e: print("  retrying:", e)
    raise SystemExit(f"could not download {url}")


norm = lambda w: re.sub(r"[^a-z0-9]", "", w.lower())
notes = get(f"{BASE}/AMICorpusAnnotations/ami_public_manual_1.6.2.zip", f"{a.cache}/annotations.zip")
if not os.path.isdir(f"{a.cache}/words"): zipfile.ZipFile(notes).extractall(a.cache)

for m in a.meetings:
    full = get(f"{BASE}/AMICorpusMirror//amicorpus/{m}/audio/{m}.Mix-Headset.wav", f"{a.cache}/{m}.wav")
    cut = f"{a.cache}/{m}-cut.wav"
    with wave.open(full) as r, wave.open(cut, "w") as w:
        w.setparams(r.getparams())
        w.writeframes(r.readframes(int(r.getframerate() * a.minutes * 60)))
    ref = []
    for f in sorted(glob.glob(f"{a.cache}/words/{m}.*.words.xml")):
        who = f.split(".")[-3]
        for e in ET.parse(f).getroot():
            if e.tag == "w" and e.get("starttime") and not e.get("punc") and norm(e.text or ""):
                t = float(e.get("starttime"))
                if t < a.minutes * 60: ref.append((t, norm(e.text), who))
    ref.sort()
    t0 = time.time()
    out = subprocess.run([APP, "--transcribe", "-", cut, "en-US"], capture_output=True, text=True).stdout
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
    print(f"{m}: {len({r[2] for r in ref})} people, found {len({h[1] for h in hyp})}; {len(ref)} words spoken, {len(hyp)} written, "
          f"{n / max(1, len(ref)):.0%} matched; right speaker {best / max(1, n):.1%}; {took:.0f} s for {a.minutes:.0f} min", flush=True)
