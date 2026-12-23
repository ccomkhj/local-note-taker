"""Write a trained network in the app's format (see Sources/NotesCore/VoiceModel.swift): batch norms folded in, Float16.

    python export.py voice.pt ../Resources/VoiceModel.bin
"""
import struct
import sys

from common import *

net = Net()
net.load_state_dict(torch.load(sys.argv[1])["net"])
net.eval()
tensors = []


def folded(conv, bn):
    s = bn.weight / (bn.running_var + bn.eps).sqrt()
    tensors.extend([conv.weight * s[:, None, None], bn.bias - bn.running_mean * s,
                    torch.tensor([float(conv.dilation[0]), float(conv.stride[0])])])


with torch.no_grad():
    folded(net.c0, net.b0)
    for b in net.bl:
        folded(b.c, b.b)
    folded(net.c1, net.b1)
    tensors += [net.at.weight[0, :, 0], net.at.bias]
    s = net.bn.weight / (net.bn.running_var + net.bn.eps).sqrt()
    tensors += [net.fc.weight * s[:, None], (net.fc.bias - net.bn.running_mean) * s + net.bn.bias]
    with open(sys.argv[2], "wb") as f:
        f.write(b"LNV1" + struct.pack("<I", len(tensors)))
        for t in tensors:
            a = t.numpy()
            f.write(struct.pack("<I", a.ndim) + struct.pack(f"<{a.ndim}I", *a.shape) + a.astype("<f2").tobytes())
