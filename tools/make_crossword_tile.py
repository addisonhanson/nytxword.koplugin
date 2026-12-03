#!/usr/bin/env python3
"""Build kindle/Crossword.sh: a Kindle library tile that starts KOReader and
opens the crossword plugin straight away.

It copies the pattern of KOReader's own documents/KOReader.sh (a "scriptlet"
the Kindle shows as a book). Before launching KOReader it creates
koreader/nytxword/open-on-start; nytxword.koplugin sees that file at startup,
deletes it and shows the Crossword home.

Usage: python3 tools/make_crossword_tile.py   (needs Pillow)
"""
import base64
import io
import pathlib

from PIL import Image, ImageDraw, ImageFont

ROOT = pathlib.Path(__file__).resolve().parent.parent
OUT = ROOT / "kindle" / "Crossword.sh"

# 5x5 corner of a grid: # = black square, o = circled square
PATTERN = [
    "...#.",
    "..o..",
    "#....",
    "..o.#",
    ".#...",
]


def icon_png() -> bytes:
    w, h = 600, 900
    img = Image.new("L", (w, h), 255)
    d = ImageDraw.Draw(img)
    cell, n = 96, 5
    gx, gy = (w - cell * n) // 2, 110
    for r, row in enumerate(PATTERN):
        for c, ch in enumerate(row):
            x, y = gx + c * cell, gy + r * cell
            d.rectangle([x, y, x + cell, y + cell], fill=0 if ch == "#" else 255,
                        outline=0, width=4)
            if ch == "o":
                d.ellipse([x + 8, y + 8, x + cell - 8, y + cell - 8], outline=0, width=4)
    d.rectangle([gx, gy, gx + cell * n, gy + cell * n], outline=0, width=10)
    try:
        font = ImageFont.truetype("DejaVuSans-Bold.ttf", 84)
    except OSError:
        font = ImageFont.load_default(size=84)
    text = "Crossword"
    tw = d.textlength(text, font=font)
    d.text(((w - tw) / 2, gy + cell * n + 90), text, font=font, fill=0)
    buf = io.BytesIO()
    img.save(buf, "PNG", optimize=True)
    return buf.getvalue()


SCRIPT = """#!/bin/sh
# Name: Crossword
# Author: nytxword
# Icon: data:image/png;base64,{icon}
# DontUseFBInk

# Ask nytxword.koplugin to show the Crossword home as soon as KOReader starts.
mkdir -p /mnt/us/koreader/nytxword
touch /mnt/us/koreader/nytxword/open-on-start

/var/local/kmc/bin/kpm launch koreader --asap
"""


def main():
    OUT.parent.mkdir(exist_ok=True)
    icon = base64.b64encode(icon_png()).decode()
    OUT.write_text(SCRIPT.format(icon=icon))
    print(f"wrote {OUT} ({OUT.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
