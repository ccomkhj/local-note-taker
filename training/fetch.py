"""Download a speech corpus shard by shard, keeping a limited amount per speaker, so the disk never holds all of it.

    python fetch.py <name> <dataset path on Hugging Face> <max seconds per chapter> <max seconds per speaker> <shard>…
"""
import collections
import io
import json
import os
import subprocess
import sys
import time

import numpy as np
import pyarrow.parquet as pq
import soundfile as sf

name, base = sys.argv[1:3]
per_chapter, per_speaker = float(sys.argv[3]) * 16000, float(sys.argv[4]) * 16000
out, index, position = open(f"pack/{name}.i16", "wb"), [], 0
chapters, speakers = collections.Counter(), collections.Counter()

for shard in sys.argv[5:]:
    file = f"pack/{name}.parquet"
    for _ in range(8):
        if subprocess.run(["curl", "-sfL", f"https://huggingface.co/datasets/{base}/{shard}", "-o", file]).returncode == 0:
            break
        time.sleep(30)
    else:
        print("skipped", shard, flush=True)
        continue
    for batch in pq.ParquetFile(file).iter_batches(64, columns=["audio", "speaker_id", "chapter_id"]):
        for row in batch.to_pylist():
            s, c = str(row["speaker_id"]), str(row["chapter_id"])
            if chapters[s, c] >= per_chapter or speakers[s] >= per_speaker:
                continue
            x, rate = sf.read(io.BytesIO(row["audio"]["bytes"]), dtype="int16")
            if x.ndim > 1:
                x = x[:, 0]
            if rate != 16000 or len(x) < 32000:
                continue
            out.write(x.tobytes())
            index.append((s, c, position, len(x)))
            position += len(x)
            chapters[s, c] += len(x)
            speakers[s] += len(x)
    os.remove(file)
    out.flush()
    json.dump(index, open(f"pack/{name}.json", "w"))
    print(shard, len(speakers), "speakers,", round(position / 16000 / 3600, 1), "hours", flush=True)
