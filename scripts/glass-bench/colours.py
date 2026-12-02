#!/usr/bin/env python3
"""Compares the colour chart on a screen with its copy in a session's picture.

    colours.py <screen.png> <chart.out> <x>,<y>,<scale>

screen.png is a picture of the whole screen with the chart and the session
on it. chart.out is what the chart printed: where each patch is. The last
argument says where the session shows the screen and how large, which is
the last line `bench.sh run` prints for the same windows.

Prints, for each patch, what the screen shows and what the copy shows, and
the largest difference in each block. Needs Pillow: pip install pillow.
"""
import sys

from PIL import Image

if len(sys.argv) != 4:
    sys.exit(__doc__)
image = Image.open(sys.argv[1]).convert("RGB")
corner_x, corner_y, scale = (float(value) for value in sys.argv[3].split(","))


def mean(x, y, reach):
    total = [0, 0, 0]
    count = 0
    for dy in range(-reach, reach + 1):
        for dx in range(-reach, reach + 1):
            pixel = image.getpixel((int(round(x)) + dx, int(round(y)) + dy))
            for channel in range(3):
                total[channel] += pixel[channel]
            count += 1
    return tuple(round(value / count, 1) for value in total)


largest = {}
for line in open(sys.argv[2]):
    parts = line.rstrip("\n").split("\t")
    if len(parts) != 4:
        continue
    block, name, x, y = parts[0], parts[1], int(parts[2]), int(parts[3])
    screen = mean(x, y, 6)
    copy = mean(corner_x + x * scale, corner_y + y * scale, 3)
    difference = tuple(round(c - s, 1) for s, c in zip(screen, copy))
    largest[block] = max(largest.get(block, 0), max(abs(value) for value in difference))
    print(f"{block:5} {name:12} screen {str(screen):22} copy {str(copy):22} differs by {difference}")
print("largest difference of 255:", largest)
