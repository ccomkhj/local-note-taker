"""Temporary experiment: prep.py variant file.wav changes the sound before it's recognized."""
import sys, wave, numpy as np
if __name__ == "__main__":
    v, path = sys.argv[1:]; w = wave.open(path); par = w.getparams(); x = np.frombuffer(w.readframes(w.getnframes()), "<i2").astype(np.float32) / 32768; w.close()

def denoise(x, floor=.25):
    N, H = 512, 128; win = np.hanning(N + 1)[:N]; n = (len(x) - N) // H + 1
    X = np.fft.rfft(np.lib.stride_tricks.sliding_window_view(x, N)[::H][:n] * win); P = abs(X) ** 2
    S = P.copy()
    for i in range(1, n): S[i] = .9 * S[i - 1] + .1 * P[i]
    B = 1250  # noise: the quietest moment of each band in the last ten seconds
    M = np.stack([S[max(0, i - B):i + 63].min(0) for i in range(0, n, 62)]); noise = np.repeat(M, 62, 0)[:n] * 2
    G = np.empty_like(P); prev = np.zeros(P.shape[1])
    for i in range(n):  # decision-directed Wiener
        post = P[i] / (noise[i] + 1e-12); prio = .97 * prev + .03 * np.maximum(post - 1, 0); g = np.maximum(prio / (1 + prio), floor); G[i] = g; prev = g * g * post
    y = np.zeros(len(x)); Y = np.fft.irfft(X * G) * win
    for i in range(n): y[i * H:i * H + N] += Y[i]
    return (y / 1.5).astype(np.float32)

def level(x, target=.06, most=40., down=.012):
    F = 320; f = x[:len(x) // F * F].reshape(-1, F); r = np.sqrt((f ** 2).mean(1) + 1e-12); lv = None; noise = r[:50].min(); g = np.empty(len(r))
    for i, e in enumerate(r):
        noise = min(e, noise * 1.002) if e > noise else e
        if e > 2.5 * noise: lv = e if lv is None else lv + (e - lv) * (.2 if e > lv else down)
        g[i] = np.clip(target / lv, 1, most) if lv else 1
    print(f"   gain {np.percentile(g, 10):.0f}-{np.percentile(g, 90):.0f}")
    gg = np.interp(np.arange(len(x)), np.arange(len(g)) * F, g); y = x * gg
    return np.where(abs(y) > .5, np.sign(y) * (.5 + .5 * np.tanh((abs(y) - .5) / .5)), y).astype(np.float32)


def highpass(x, f=120):
    X = np.fft.rfft(x); q = np.fft.rfftfreq(len(x), 1 / 16000); return np.fft.irfft(X * (q ** 4 / (q ** 4 + f ** 4)), len(x)).astype(np.float32)

# Average spectrum of speech close to the mouth, dB in bands from 100 Hz to 8 kHz (from the headset recordings).
def bands(x):
    N = 512; f = np.lib.stride_tricks.sliding_window_view(x, N)[::256] * np.hanning(N); P = abs(np.fft.rfft(f)) ** 2; e = P.sum(1)
    P = P[e > np.percentile(e, 80)]; q = np.fft.rfftfreq(N, 1 / 16000); edges = np.geomspace(100, 8000, 13)
    return np.sqrt(edges[1:] * edges[:-1]), np.array([10 * np.log10(P[:, (q >= a) & (q <= b)].mean() + 1e-12) for a, b in zip(edges, edges[1:])])
NEAR = [14.2, 13.5, 13.9, 11.5, 11.4, 4.8, -2.3, -3.8, -9.3, -13.8, -17.1, -22.9]
def eq(x):
    c, b = bands(x); d = np.array(NEAR) - b; d = np.clip(d - np.median(d), -10, 10); X = np.fft.rfft(x); q = np.fft.rfftfreq(len(x), 1 / 16000)
    return np.fft.irfft(X * 10 ** (np.interp(np.log(q + 1), np.log(c + 1), d) / 20), len(x)).astype(np.float32)

def dereverb(x, block=60, taps=10):
    from nara_wpe.wpe import wpe_v8; from nara_wpe.utils import stft, istft
    out = []
    for i in range(0, len(x), block * 16000):
        y = x[i:i + block * 16000][None]; Y = stft(y, size=512, shift=128).transpose(2, 0, 1)
        out.append(istft(wpe_v8(Y, taps=taps, delay=3, iterations=3, statistics_mode="full").transpose(1, 2, 0), size=512, shift=128)[0][:y.shape[1]])
    return np.concatenate(out).astype(np.float32)

if __name__ == "__main__":
    for step in v.split("-"):
        x = {"none": lambda x: x, "denoise": denoise, "level": level, "loud": lambda x: level(x, .12, 60), "fast": lambda x: level(x, down=.05),
             "louder": lambda x: level(x, .2, 80), "loudfast": lambda x: level(x, .12, 60, .05), "loudest": lambda x: level(x, .3, 120, .05), "hp": highpass, "eq": eq, "wpe": dereverb}[step](x)
    w = wave.open(path, "w"); w.setparams(par); w.writeframes((np.clip(x, -1, 1) * 32767).astype("<i2").tobytes()); w.close()
