"""Train the voice fingerprint network.

    python train.py data=libri mins=130 out=read.pt
    python train.py data=libri,voxpopuli,ami mins=100 lr=1.5e-3 init=read.pt out=voice.pt

It learns to tell the training speakers apart from 1.3–2.5 seconds of speech (additive angular margin plus a contrastive
loss between two clips of the same person). Clips get room echo, noise, telephone-like filtering, clipping and different
levels, because calls sound nothing like audiobooks.
"""
import glob
import math
import random
import sys
import time

import scipy.signal as sg
import soundfile as sf

from common import *

config = dict(a.split("=") for a in sys.argv[1:])
minutes, out = float(config["mins"]), config["out"]
BATCH = 128  # two clips each of 64 speakers
data = Pack(config["data"].split(","))
SPEAKERS = len(data.speakers)
# How many of a batch's speakers come from each corpus: spontaneous speech counts for more than its amount.
SHARE = {"libri": 26, "voxpopuli": 26, "ami": 12} if len(config["data"].split(",")) > 1 else {"libri": BATCH // 2}
groups = {c: [i for i, s in enumerate(data.speakers) if s.startswith(c)] for c in SHARE}

random.seed(1)
rooms = glob.glob("data/RIRS_NOISES/simulated_rirs/*room/Room0[0-4]*/*.wav") + glob.glob("data/RIRS_NOISES/real_rirs_isotropic_noises/*rir*.wav")
noises = glob.glob("data/RIRS_NOISES/pointsource_noises/*.wav")
random.shuffle(rooms)


def one_channel(file):
    x, _ = sf.read(file, dtype="float32", always_2d=True)
    return x[:, random.randrange(x.shape[1])]


def impulse(file):
    h = one_channel(file)[:8000]
    h = h[np.argmax(np.abs(h)):]
    return h / np.sqrt((h ** 2).sum() + 1e-9)


rooms = [impulse(f) for f in rooms[:1500]]
noises = [one_channel(f)[:160000] for f in noises]
hiss = np.random.default_rng(0).standard_normal(1000000).astype(np.float32)
bands = [sg.butter(4, [lo, hi], "band", fs=RATE, output="sos") for lo in (50, 100, 200, 300) for hi in (3400, 3800, 5000, 6500, 7400)]


def degrade(x):
    n = len(x)
    if random.random() < .35:
        x = sg.oaconvolve(x, random.choice(rooms))[:n]
    level, q = np.sqrt((x ** 2).mean() + 1e-10), random.random()
    if q < .3:
        noise = random.choice(noises)
        if len(noise) < n:
            noise = np.tile(noise, n // len(noise) + 1)
        o = random.randrange(len(noise) - n + 1)
        noise = noise[o:o + n]
        x = x + noise * level / np.sqrt((noise ** 2).mean() + 1e-10) * 10 ** (-random.uniform(5, 20) / 20)
    elif q < .5:
        o = random.randrange(900000)
        x = x + hiss[o:o + n] * level * 10 ** (-random.uniform(10, 30) / 20)
    if random.random() < .4:
        x = sg.sosfilt(random.choice(bands), x)
    if random.random() < .2:
        c = np.abs(x).max() * random.uniform(.2, .7)
        x = np.clip(x, -c, c)
    x = x / (np.abs(x).max() + 1e-9) * 10 ** (-random.uniform(1, 30) / 20)
    if random.random() < .3:
        x = np.round(x * 2048) / 2048
    return x.astype(np.float32)


class Batches(torch.utils.data.IterableDataset):
    def __iter__(self):
        worker = torch.utils.data.get_worker_info()
        random.seed((worker.id if worker else 0) * 1000 + int(time.time()))
        while True:
            n = int(random.uniform(1.3, 2.5) * RATE)
            x, y = np.zeros((BATCH, n), np.float32), np.zeros(BATCH, np.int64)
            chosen = [k for c, n in SHARE.items() for k in random.sample(groups[c], n)]
            for b in range(BATCH):
                k = chosen[b // 2]
                _, audio, start, length = data.utterances[random.choice(data.by_speaker[k])]
                o = random.randrange(max(1, length - n))
                clip = np.asarray(audio[start + o:start + o + min(n, length - o)], np.float32) / 32768
                if len(clip) < n:
                    clip = np.pad(clip, (0, n - len(clip)), mode="wrap")
                x[b], y[b] = degrade(clip), k
            yield torch.from_numpy(x), torch.from_numpy(y)


def equal_error_rate(net):
    """On 1.5-second clips of speakers never trained on: how often it's wrong when both kinds of mistake are equally likely."""
    dev, rng, clips, who, n = Pack(["dev"]), random.Random(0), [], [], 24000
    for k in range(len(dev.speakers)):
        for i in rng.sample(dev.by_speaker[k], min(20, len(dev.by_speaker[k]))):
            _, audio, start, length = dev.utterances[i]
            o = rng.randrange(length - n)
            clips.append(np.asarray(audio[start + o:start + o + n], np.float32) / 32768)
            who.append(k)
    net.eval()
    with torch.no_grad():
        x = torch.tensor(np.stack(clips))
        e = torch.cat([F.normalize(net(features(x[i:i + 100]))) for i in range(0, len(x), 100)])
    net.train()
    who, (a, b) = np.array(who), np.triu_indices(len(who), 1)
    order = np.argsort(-(e @ e.T).numpy()[a, b])
    same = (who[a] == who[b])[order]
    false_accept, false_reject = np.cumsum(~same) / (~same).sum(), 1 - np.cumsum(same) / same.sum()
    i = np.argmin(np.abs(false_accept - false_reject))
    return (false_accept[i] + false_reject[i]) / 2


if __name__ == "__main__":
    print(SPEAKERS, "speakers,", len(data.utterances), "utterances,", len(rooms), "rooms,", len(noises), "noises", flush=True)
    torch.set_num_threads(int(config.get("threads", "3")))
    net = Net()
    if "init" in config:
        net.load_state_dict(torch.load(config["init"])["net"])
    centers = nn.Parameter(torch.empty(SPEAKERS, 192))
    nn.init.xavier_normal_(centers)
    scale = nn.Parameter(torch.tensor(15.))
    optimizer = torch.optim.AdamW([*net.parameters(), centers, scale], lr=1e-3, weight_decay=2e-4, betas=(.9, .98))
    batches = iter(torch.utils.data.DataLoader(Batches(), batch_size=None, num_workers=int(config.get("workers", "1")), prefetch_factor=4))
    peak, begin, step, total, right = float(config.get("lr", "2e-3")), time.time(), 0, 0, 0
    checked = begin
    # The schedule follows the clock, so that it always finishes in time.
    while (done := (time.time() - begin) / 60 / minutes) < 1:
        warm_up = min(1, done / .05 + .02)
        for g in optimizer.param_groups:
            g["lr"] = peak * warm_up * (.5 * (1 + math.cos(math.pi * max(0, (done - .05) / .95))) + 1e-3)
        x, y = next(batches)
        m = features(x)
        band = random.randrange(BANDS - 8)
        m[:, band:band + random.randrange(1, 8)] = 0
        with torch.autocast("cpu", torch.bfloat16):
            e = net(m)
        e = F.normalize(e.float())
        cos = e @ F.normalize(centers).T
        margin = .2 * min(1, max(0, done - (.05 if "init" in config else .15)) / (.15 if "init" in config else .35))
        target = cos.gather(1, y[:, None]).clamp(-1 + 1e-6, 1 - 1e-6)
        shifted = target * math.cos(margin) - (1 - target * target).sqrt() * math.sin(margin)
        loss = F.cross_entropy(cos.scatter(1, y[:, None], shifted) * 30, y)
        pairs, diagonal = (e[0::2] @ e[1::2].T) * scale.clamp(1, 50), torch.arange(BATCH // 2)
        loss = loss + .5 * (F.cross_entropy(pairs, diagonal) + F.cross_entropy(pairs.T, diagonal))
        optimizer.zero_grad()
        loss.backward()
        nn.utils.clip_grad_norm_(net.parameters(), 5)
        optimizer.step()
        step += 1
        total += loss.item()
        right += (cos.argmax(1) == y).float().mean().item()
        if step % 100 == 0:
            line = f"{step} {done:.2f} loss {total / 100:.3f} right {right / 100:.3f} {step * BATCH / (time.time() - begin):.0f}/s"
            total = right = 0
            if time.time() - checked > 200:
                line += f" EER {equal_error_rate(net) * 100:.2f}"
                checked = time.time()
                torch.save({"net": net.state_dict()}, out)
            print(line, flush=True)
    torch.save({"net": net.state_dict()}, out)
    print(f"EER {equal_error_rate(net) * 100:.2f}")
