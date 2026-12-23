"""pixels.py — read a screenshot on the host, for a driver.

usage: pixels.py share <png> <RRGGBB> <x,y,w,h>...
       pixels.py changed <png> <png> <x,y,w,h>

share    one line per rectangle: how much of it, in %, has that colour.
changed  how many pixels of the rectangle differ between the two pictures, and
         the box around them: "<count> <x,y,w,h>", or "0 -".

A channel may be off by TOLERANCE in `share`, which takes in a fill of 85%
opacity over any background, and by NOISE in `changed`.
"""

import sys

from PIL import Image, ImageChops

TOLERANCE = 48
NOISE = 16


def load(path, box):
    x, y, w, h = map(int, box.split(","))
    with Image.open(path) as image:
        return image.convert("RGB").crop((x, y, x + w, y + h))


def over(image, limit):
    """A mask of the pixels with a channel above the limit."""
    r, g, b = (band.point(lambda v: 255 if v > limit else 0) for band in image.split())
    return ImageChops.lighter(ImageChops.lighter(r, g), b)


def share(path, colour, *boxes):
    want = tuple(bytes.fromhex(colour))
    for box in boxes:
        part = load(path, box)
        off = over(ImageChops.difference(part, Image.new("RGB", part.size, want)), TOLERANCE)
        print(round(100 * off.histogram()[0] / (part.width * part.height)))


def changed(path, other, box):
    x, y, _, _ = map(int, box.split(","))
    mask = over(ImageChops.difference(load(path, box), load(other, box)), NOISE)
    if (found := mask.getbbox()) is None:
        print("0 -")
        return
    left, top, right, bottom = found
    print(mask.histogram()[255], f"{x + left},{y + top},{right - left},{bottom - top}")


if __name__ == "__main__":
    command, *args = sys.argv[1:] or [""]
    if command == "share" and len(args) >= 3:
        share(*args)
    elif command == "changed" and len(args) == 3:
        changed(*args)
    else:
        sys.exit(__doc__)
