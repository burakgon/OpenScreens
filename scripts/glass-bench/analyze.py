#!/usr/bin/env python3
"""Reads what the meter wrote and says how the viewer's copy did.

    analyze.py <meter.jsonl> [--label NAME] [--top top.txt] [--report report.json]
    analyze.py --first-picture <meter.jsonl> <started, in microseconds of uptime> [--label NAME]

For every frame of the stimulus: when the display first showed it in the
stimulus itself, and when it first showed it in the viewer's window. The
difference is the delay a person looking at the viewer sees, and it is
counted in the display's own refreshes.
"""
import collections
import json
import statistics
import sys


def load(path):
    rows = []
    for line in open(path):
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if "t" in row:
            rows.append(row)
    return rows


def size_of(code):
    return (round(code["w"] / 8), round(code["h"] / 8))


def analyze(path, label):
    rows = load(path)
    if not rows:
        print(f"{label}: the meter saw nothing")
        return
    # The stimulus itself is the largest box; its copy is the next one down.
    seen = collections.Counter(size_of(code) for row in rows for code in row["codes"])
    sizes = sorted(seen, key=lambda size: -size[0] * size[1])
    if len(sizes) < 2:
        print(f"{label}: found only the stimulus and no copy of it")
        return
    source_size, copy_size = sizes[0], sizes[1]
    first_source, first_copy = {}, {}
    copy_changes = 0
    last_copy = None
    unreadable = 0
    copies = 0
    source_boxes, copy_boxes = [], []
    for row in rows:
        for code in row["codes"]:
            size = size_of(code)
            if size == source_size and code["ok"]:
                first_source.setdefault(code["n"], row["t"])
                source_boxes.append(code)
            elif size == copy_size:
                copies += 1
                if not code["ok"]:
                    unreadable += 1
                    continue
                copy_boxes.append(code)
                first_copy.setdefault(code["n"], row["t"])
                if code["n"] != last_copy:
                    copy_changes += 1
                    last_copy = code["n"]
    delays = sorted(
        (first_copy[n] - first_source[n]) / 1000
        for n in first_copy
        if n in first_source and first_copy[n] >= first_source[n])
    if not delays:
        print(f"{label}: the copy never showed a frame the stimulus was seen to show")
        return
    seconds = (rows[-1]["t"] - rows[0]["t"]) / 1e6
    refresh = statistics.median((b["t"] - a["t"]) / 1000 for a, b in zip(rows, rows[1:]))
    shown = 100 * len([n for n in first_source if n in first_copy]) / max(1, len(first_source))
    late = collections.Counter(round(delay / refresh) for delay in delays)
    late = {refreshes: round(100 * count / len(delays), 1) for refreshes, count in sorted(late.items())}

    def middle(boxes, key):
        return statistics.median(box[key] for box in boxes)

    scale = middle(copy_boxes, "w") / middle(source_boxes, "w")
    corner = (middle(copy_boxes, "x") - middle(source_boxes, "x") * scale,
              middle(copy_boxes, "y") - middle(source_boxes, "y") * scale)

    print(f"{label}: {shown:.1f}% of the frames shown "
          f"({copy_changes / seconds:.1f} a second of {len(first_source) / seconds:.1f}), "
          f"{100 * unreadable / max(1, copies):.1f}% of the copies unreadable")
    print(f"   refreshes late, percent of frames: {late}   (a refresh is {refresh:.1f} ms; "
          f"median {statistics.median(delays):.1f} ms, longest {delays[-1]:.1f} ms)")
    print(f"   the copy is at {corner[0]:.1f},{corner[1]:.1f} at {scale:.4f} of the screen's size")


def processors(path):
    """The mean of what `top` said of each process, leaving its first sample out."""
    samples = collections.defaultdict(list)
    for line in open(path):
        parts = line.split()
        if len(parts) >= 3:
            try:
                samples[" ".join(parts[1:-1])].append(float(parts[-1]))
            except ValueError:
                pass
    means = {name: round(sum(values[1:]) / max(1, len(values) - 1), 1) for name, values in samples.items()}
    print("   percent of one processor core:", means)


def report(path):
    try:
        said = json.load(open(path))
    except (OSError, ValueError):
        print("   the app left no report")
        return
    keys = ("phase", "activeQuality", "bitrateKbps", "framesPerSecond", "framebuffer")
    print("   the app's own report:",
          {key: round(said[key], 1) if isinstance(said.get(key), float) else said.get(key) for key in keys})


def first_picture(path, started, label):
    for row in load(path):
        valid = sorted((code for code in row["codes"] if code["ok"]), key=lambda code: -code["w"] * code["h"])
        if len(valid) >= 2:
            copy = valid[1]
            print(f"{label}: the first picture was on the glass {(row['t'] - started) / 1000:.0f} ms "
                  f"after the app was started, showing a frame {(row['t'] - copy['us']) / 1000:.0f} ms old")
            return
    print(f"{label}: no picture of the other screen was seen")


def option(arguments, name):
    if name in arguments:
        index = arguments.index(name)
        value = arguments[index + 1]
        del arguments[index:index + 2]
        return value
    return None


if __name__ == "__main__":
    arguments = sys.argv[1:]
    label = option(arguments, "--label")
    top = option(arguments, "--top")
    said = option(arguments, "--report")
    if arguments and arguments[0] == "--first-picture":
        first_picture(arguments[1], int(arguments[2]), label or arguments[1])
    elif arguments:
        analyze(arguments[0], label or arguments[0])
        if top:
            processors(top)
        if said:
            report(said)
    else:
        print(__doc__)
