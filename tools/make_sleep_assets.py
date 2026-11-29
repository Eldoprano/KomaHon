#!/usr/bin/env python3
"""Build KomaHon's e-ink sleep screen images from the colour logo.

    uv run --with pillow python tools/make_sleep_assets.py path/to/koma-hon.png

Writes plugins/mangalibrary.koplugin/assets/sleep_logo.png (the logo) and
sleep_name.png (the "komahon" lettering cut out of the logo): grayscale,
full 758x1024 canvases (Kobo Glo), so the device shows them without scaling.
"""
from collections import deque
from pathlib import Path
import sys

from PIL import Image, ImageFilter

W, H = 758, 1024
OUT = Path(__file__).resolve().parents[1] / "plugins/mangalibrary.koplugin/assets"


def gray_on_white(src):
    im = Image.open(src).convert("RGBA")
    bg = Image.new("RGBA", im.size, (255, 255, 255, 255))
    bg.alpha_composite(im)
    g = bg.convert("L")
    # The cream badge background becomes paper white; lines get darker.
    return g.point(lambda v: 255 if v >= 240 else max(0, int((v - 20) * 255 / 220))), im.getchannel("A")


def canvas(img, max_w, max_h):
    scale = min(max_w / img.width, max_h / img.height, 1.0)
    img = img.resize((round(img.width * scale), round(img.height * scale)), Image.LANCZOS)
    out = Image.new("L", (W, H), 255)
    out.paste(img, ((W - img.width) // 2, (H - img.height) // 2))
    # 16 gray levels, like the e-ink panel: smaller files, nothing lost.
    return out.point(lambda v: round(v / 17) * 17)


def lettering(g):
    # The word sits at the bottom of the badge; the hands above it touch the
    # band. Keep the dark blobs that reach the baseline (the letters).
    box = (150, 880, 1110, 1110)
    crop = g.crop(box)
    w, h = crop.size
    px = crop.load()
    dark = [[px[x, y] < 120 for x in range(w)] for y in range(h)]
    seen = [[False] * w for _ in range(h)]
    keep = Image.new("L", (w, h), 0)
    kp = keep.load()
    for sy in range(h):
        for sx in range(w):
            if not dark[sy][sx] or seen[sy][sx]:
                continue
            comp, q = [], deque([(sx, sy)])
            seen[sy][sx] = True
            while q:
                x, y = q.popleft()
                comp.append((x, y))
                for nx, ny in ((x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)):
                    if 0 <= nx < w and 0 <= ny < h and dark[ny][nx] and not seen[ny][nx]:
                        seen[ny][nx] = True
                        q.append((nx, ny))
            ys = [p[1] for p in comp]
            if max(ys) >= 170 and min(ys) >= 40 and len(comp) > 400:
                for x, y in comp:
                    kp[x, y] = 255
    keep = keep.filter(ImageFilter.MaxFilter(5))  # keep the antialiased edges
    word = Image.composite(crop, Image.new("L", crop.size, 255), keep)
    word = word.point(lambda v: 0 if v < 90 else v)  # solid black letters
    return word.crop(Image.eval(word, lambda v: 255 - v).getbbox())


def main():
    src = sys.argv[1]
    g, alpha = gray_on_white(src)
    badge = g.crop(alpha.point(lambda v: 255 if v > 128 else 0).getbbox())
    OUT.mkdir(parents=True, exist_ok=True)
    canvas(badge, 600, 620).save(OUT / "sleep_logo.png", optimize=True)
    canvas(lettering(g), 560, 200).save(OUT / "sleep_name.png", optimize=True)
    for name in ("sleep_logo.png", "sleep_name.png"):
        print(name, (OUT / name).stat().st_size, "bytes", flush=True)


if __name__ == "__main__":
    main()
