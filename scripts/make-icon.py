#!/usr/bin/env python3
"""Draws Resources/AppIcon.icns. Needs Pillow."""
import io, struct, pathlib
from PIL import Image, ImageDraw, ImageFilter
N = 1024
S = 2 * N
img = Image.new("RGBA", (S, S))
grad = Image.new("RGBA", (S, S))
g = ImageDraw.Draw(grad)
top, bottom = (255, 122, 89), (214, 51, 98)
for y in range(S):
    t = y / S
    g.line([(0, y), (S, y)], fill=tuple(int(a + (b - a) * t) for a, b in zip(top, bottom)) + (255,))
m = 200
mask = Image.new("L", (S, S))
ImageDraw.Draw(mask).rounded_rectangle([m, m, S - m, S - m], radius=370, fill=255)
shadow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
shadow.putalpha(mask.point(lambda v: v * 80 // 255).filter(ImageFilter.GaussianBlur(24)))
img.alpha_composite(shadow, (0, 20))
img.paste(grad, (0, 0), mask)
d = ImageDraw.Draw(img)
# Sound on the left turning into lines of text on the right.
w = 72
for i, h in enumerate([250, 520, 760, 430]):
    x = 480 + i * 140
    d.rounded_rectangle([x, S / 2 - h / 2, x + w, S / 2 + h / 2], radius=w / 2, fill="white")
for i, length in enumerate([500, 390, 500, 280]):
    y = S / 2 - 255 + i * 146
    d.rounded_rectangle([1080, y, 1080 + length, y + w], radius=w / 2, fill=(255, 255, 255, 235))
out = b""
for kind, px in [(b"icp4", 16), (b"icp5", 32), (b"ic07", 128), (b"ic08", 256), (b"ic09", 512), (b"ic10", 1024), (b"ic11", 32), (b"ic12", 64), (b"ic13", 256), (b"ic14", 512)]:
    b = io.BytesIO()
    img.resize((px, px), Image.LANCZOS).save(b, "PNG")
    out += kind + struct.pack(">I", len(b.getvalue()) + 8) + b.getvalue()
path = pathlib.Path(__file__).parent.parent / "Resources" / "AppIcon.icns"
path.write_bytes(b"icns" + struct.pack(">I", len(out) + 8) + out)
img.resize((256, 256), Image.LANCZOS).save("/tmp/icon-preview.png") if __import__("sys").argv[1:] == ["--preview"] else None
