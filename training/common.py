"""Features, network and data access shared by training and export."""
import json
import math

import numpy as np
import torch
import torch.nn as nn
import torch.nn.functional as F

RATE, WINDOW, HOP, FFT, BANDS = 16000, 400, 160, 512, 64


def mel_bank():
    hz = lambda m: 700 * (10 ** (m / 2595) - 1)
    mel = lambda f: 2595 * math.log10(1 + f / 700)
    edges = hz(np.linspace(mel(60), mel(7600), BANDS + 2))
    f = np.arange(FFT // 2 + 1) * RATE / FFT
    bank = np.zeros((BANDS, FFT // 2 + 1), np.float32)
    for i in range(BANDS):
        a, b, c = edges[i:i + 3]
        bank[i] = np.maximum(0, np.minimum((f - a) / (b - a), (c - f) / (c - b)))
    return bank


BANK = torch.tensor(mel_bank())
HANN = torch.tensor(np.hanning(WINDOW).astype(np.float32))


def features(x):
    """Audio [batch, samples] in -1…1 to log-mel [batch, 64, frames], mean-normalized over the clip.
    Must match Sources/NotesCore/VoiceFeatures.swift."""
    power = torch.fft.rfft(x.unfold(1, WINDOW, HOP) * HANN, FFT).abs() ** 2
    m = torch.log(power @ BANK.T + 1e-6).transpose(1, 2)
    return m - m.mean(2, keepdim=True)


class Block(nn.Module):
    def __init__(self, c, dilation):
        super().__init__()
        self.c = nn.Conv1d(c, c, 3, dilation=dilation, padding=dilation, bias=False)
        self.b = nn.BatchNorm1d(c)

    def forward(self, x):
        return x + F.relu(self.b(self.c(x)))


class Net(nn.Module):
    """A small time-delay network with attentive statistics pooling: features of 0.5 s or more to 192 numbers."""

    def __init__(self, c=320, embedding=192, p=768):
        super().__init__()
        self.c0 = nn.Conv1d(BANDS, c, 5, stride=2, padding=2, bias=False)
        self.b0 = nn.BatchNorm1d(c)
        self.bl = nn.ModuleList([Block(c, d) for d in (1, 2, 3, 4, 1)])
        self.c1 = nn.Conv1d(c, p, 1, bias=False)
        self.b1 = nn.BatchNorm1d(p)
        self.at = nn.Conv1d(p, 1, 1)
        self.fc = nn.Linear(2 * p, embedding)
        self.bn = nn.BatchNorm1d(embedding)

    def forward(self, m):
        x = F.relu(self.b0(self.c0(m)))
        for b in self.bl:
            x = b(x)
        x = F.relu(self.b1(self.c1(x))).float()
        w = torch.softmax(self.at(x), 2)
        mean = (x * w).sum(2)
        std = ((x * x * w).sum(2) - mean * mean).clamp(min=1e-5).sqrt()
        return self.bn(self.fc(torch.cat([mean, std], 1)).float())


class Pack:
    """Utterances written by fetch.py: one big int16 file plus an index of (speaker, chapter, position, length)."""

    def __init__(self, names, root="pack"):
        self.utterances = []
        for n in names:
            audio = np.memmap(f"{root}/{n}.i16", dtype=np.int16, mode="r")
            for speaker, chapter, start, length in json.load(open(f"{root}/{n}.json")):
                if start + length <= len(audio):
                    self.utterances.append((n + speaker, audio, start, length))
        self.speakers = sorted({u[0] for u in self.utterances})
        number = {s: i for i, s in enumerate(self.speakers)}
        self.by_speaker = [[] for _ in self.speakers]
        for i, u in enumerate(self.utterances):
            self.by_speaker[number[u[0]]].append(i)
