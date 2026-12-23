"""Download speech with known speakers from Hugging Face, keeping a limited amount per speaker, so the disk never holds
a whole corpus. Reads only the parts of the files it needs.

    python fetch.py libri       pack/libri.i16, 208 hours, 2,338 speakers      LibriSpeech, CC BY 4.0
    python fetch.py dev         pack/dev.i16, 4 hours, 40 other speakers       LibriSpeech, CC BY 4.0
    python fetch.py voxpopuli   speeches in the European Parliament            VoxPopuli, CC0
    python fetch.py ami         meetings, one headset per person               AMI, CC BY 4.0
"""
import collections
import io
import json
import sys
import time
import urllib.request

import numpy as np
import pyarrow.parquet as pq
import soundfile as sf


class Remote(io.RawIOBase):
    """A file on the web, read piece by piece."""

    def __init__(self, url):
        self.url, self.position = url, 0
        with urllib.request.urlopen(urllib.request.Request(url, headers={"Range": "bytes=0-0"}), timeout=60) as r:
            self.size = int(r.headers["Content-Range"].split("/")[1])

    def readable(self): return True
    def seekable(self): return True
    def tell(self): return self.position

    def seek(self, offset, whence=0):
        self.position = {0: offset, 1: self.position + offset, 2: self.size + offset}[whence]
        return self.position

    def read(self, n=-1):
        end = self.size if n < 0 else min(self.size, self.position + n)
        if end <= self.position:
            return b""
        for wait in (1, 5, 20, 60, None):
            try:
                request = urllib.request.Request(self.url, headers={"Range": f"bytes={self.position}-{end - 1}"})
                with urllib.request.urlopen(request, timeout=120) as r:
                    data = r.read()
                self.position += len(data)
                return data
            except OSError:
                if wait is None:
                    raise
                time.sleep(wait)

    def readinto(self, buffer):
        data = self.read(len(buffer))
        buffer[:len(data)] = data
        return len(data)


LIBRI = [("clean.100", 14), ("clean.360", 48), ("other.500", 64)]
# VoxPopuli files are large and shuffled: two or three pieces of the first one already have most of the speakers.
PARLIAMENT = dict(en=(30, 3), de=(16, 3), fr=(13, 2), fi=(2, 2), es=(10, 2), pl=(6, 2), it=(5, 2), ro=(5, 2), hu=(4, 2), cs=(4, 2),
                  nl=(3, 2), hr=(3, 2), sk=(2, 2), sl=(1, 1), lt=(1, 1), et=(1, 1))


def sources(name):
    """(file, how many pieces of it, column that tells sessions apart, seconds per session, seconds per speaker)"""
    if name == "libri":
        for part, n in LIBRI:
            for i in range(n):
                yield f"openslr/librispeech_asr/resolve/main/all/train.{part}/{i:04d}.parquet", None, "chapter_id", 150, 400
    elif name == "dev":
        yield "openslr/librispeech_asr/resolve/main/all/validation.clean/0000.parquet", None, "chapter_id", 200, 480
    elif name == "voxpopuli":
        for language, (n, pieces) in PARLIAMENT.items():
            yield f"facebook/voxpopuli/resolve/main/{language}/train-00000-of-{n:05d}.parquet", pieces, "language", 120, 240
    elif name == "ami":  # the training meetings: nobody in them takes part in the development and test meetings
        for i in range(42):
            yield f"edinburghcstr/ami/resolve/main/ihm/train-{i:05d}-of-00042.parquet", None, "meeting_id", 150, 450


name = sys.argv[1]
out, index, position = open(f"pack/{name}.i16", "wb"), [], 0
sessions, speakers = collections.Counter(), collections.Counter()
for file, pieces, column, per_session, per_speaker in sources(name):
    f = pq.ParquetFile(io.BufferedReader(Remote("https://huggingface.co/datasets/" + file), 1 << 22))
    groups = range(min(pieces or f.num_row_groups, f.num_row_groups))
    for batch in f.iter_batches(50, row_groups=groups, columns=["audio", "speaker_id", column]):
        for row in batch.to_pylist():
            who, session = str(row["speaker_id"]), str(row[column])
            if who == "None" or sessions[who, session] >= per_session * 16000 or speakers[who] >= per_speaker * 16000:
                continue
            x, rate = sf.read(io.BytesIO(row["audio"]["bytes"]), dtype="float32")  # some files hold floats, some integers
            if x.ndim > 1:
                x = x[:, 0]
            if rate != 16000 or len(x) < 1.8 * 16000:
                continue
            x = (np.clip(x[:20 * 16000], -1, 1) * 32767).astype(np.int16)
            if np.abs(x).max() < 100:
                continue  # silence teaches wrong names
            out.write(x.tobytes())
            index.append((who, session, position, len(x)))
            position += len(x)
            sessions[who, session] += len(x)
            speakers[who] += len(x)
    out.flush()
    json.dump(index, open(f"pack/{name}.json", "w"))
    print(file, len(speakers), "speakers,", round(position / 16000 / 3600, 1), "hours", flush=True)
