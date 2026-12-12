#!/usr/bin/env python3
"""Find the side buttons painted on each iPhone bezel in assets/bezels.

Usage (from app/): python3 -I tool/bezel_buttons.py

A button is a run of rows where the image's opaque edge sticks out past
the body's edge. Left runs, top to bottom, are the action button or mute
switch (when there are three), volume up and volume down; the top right run
is the side (lock) button. The Camera Control sits flush and is not found.
Each button is written to bezels.json as [x, y, width, height], fractions
of the image, since the WebP art is smaller than the catalog's pixels.
"""
import json
import os
from collections import Counter

from PIL import Image

DIR = "assets/bezels"


def runs(alpha, side):
    w, h = alpha.size
    px = alpha.load()
    xs = range(w) if side == "left" else range(w - 1, -1, -1)
    edge = [next((x for x in xs if px[x, y] > 128), None) for y in range(h)]
    body = Counter(e for e in edge[h // 4 : 3 * h // 4] if e is not None).most_common(1)[0][0]
    out, start = [], None
    for y, e in enumerate(edge + [None]):
        sticks = e is not None and (e < body - 2 if side == "left" else e > body + 2)
        if sticks and start is None:
            start = y
        elif not sticks and start is not None:
            if y - start > 10:
                outer = min(edge[start:y]) if side == "left" else max(edge[start:y]) + 1
                x0, x1 = sorted((outer, body))
                out.append([x0 / w, start / h, (x1 - x0) / w, (y - start) / h])
            start = None
    return out


def main():
    path = os.path.join(DIR, "bezels.json")
    catalog = json.load(open(path))
    for name, entry in catalog.items():
        alpha = Image.open(os.path.join(DIR, name + ".webp")).getchannel("A")
        left, right = runs(alpha, "left"), runs(alpha, "right")
        buttons = dict(zip(["volume-up", "volume-down"], left[-2:]))
        if right:
            buttons["power"] = right[0]
        entry["buttons"] = {k: [round(v, 5) for v in r] for k, r in buttons.items()}
    with open(path, "w") as f:
        json.dump(catalog, f, indent=1, sort_keys=True)
        f.write("\n")


if __name__ == "__main__":
    main()
