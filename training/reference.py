"""Print what the network makes of a synthetic buzz, for the test `sameResultAsInTraining` in Tests/NotesCoreTests/VoiceModelTests.swift.

    python reference.py voice.pt
"""
import sys

from common import *

net = Net()
net.load_state_dict(torch.load(sys.argv[1])["net"])
net.eval()


def buzz(pitch):
    t = np.arange(24000) / RATE
    return sum(np.sin(2 * np.pi * h * pitch * t * (1 + 0.05 * t)) / h for h in range(1, 21)) * 0.1


with torch.no_grad():
    for pitch in (110, 210):
        v = F.normalize(net(features(torch.tensor(buzz(pitch), dtype=torch.float32)[None])))[0]
        print(pitch, [round(x, 4) for x in v[:8].tolist()])
