# The glass bench

Measures what a person looking at a session sees: how many of the frames
the other screen drew are shown, how many display refreshes late, and what
it costs the processor. It reads all of it off the display, so it measures
any app the same way and takes nothing on the app's word.
[docs/PERFORMANCE.md](../../docs/PERFORMANCE.md) has what it measured.

```sh
scripts/glass-bench/bench.sh setup                # build the three small apps, once
scripts/glass-bench/bench.sh build . now          # build OpenScreens from this tree, as "now"
scripts/glass-bench/bench.sh run now hp-1 highPerformance motion 16 OPENSCREENS_RESOLUTION=remote
scripts/glass-bench/bench.sh run now std-1 standard scroll 16
```

It needs one Mac with Screen Sharing turned on, and Xcode. It is not part
of `swift test` or of CI.

## How it works

**Stimulus** is a window that draws, on every frame, when that frame is due
on the display: 88 bits in a block of black and white cells framed in
magenta, with a counter and a checksum. Below the block it shows one of
three loads:

| Load | What changes |
|---|---|
| `calm` | Nothing but the block: a desktop someone is reading. |
| `scroll` | A page of code going by. |
| `motion` | Most of the window, every frame: a video or a game. |

**The session** is OpenScreens connected to the Mac it runs on, so its
window shows the stimulus again, later.

**GlassMeter** takes every picture the display shows, through
ScreenCaptureKit, finds the block and its copy in it, and writes down what
each says. A frame the stimulus showed in one picture and the copy showed
two pictures later was two refreshes late. A copy whose checksum fails was
made of two frames at once, which is tearing, and is counted as unreadable.
A frame whose number the copy never showed was dropped.

Both are read from the same picture, so the display's own delay is in
neither, and nothing depends on a camera or on clocks that have to agree.

## What a run prints

```
hp-1: 99.8% of the frames shown (50.0 a second of 50.0), 0.0% of the copies unreadable
   refreshes late, percent of frames: {2: 100.0}   (a refresh is 20.0 ms; median 40.0 ms, longest 40.0 ms)
   the copy is at 1080.0,454.0 at 0.3718 of the screen's size
   percent of one processor core: {'WindowServer': 37.1, 'OpenScreens': 21.6, 'Stimulus': 2.9, 'GlassMeter': 3.2}
   the app's own report: {'phase': 'connected', 'activeQuality': 'highPerformance', …}
```

Everything a run made is kept in `~/glass-bench/runs/<name>`, and a name is
used once: nothing is written over.

## Things to know before trusting a number

- **Two refreshes is what there is to be had here.** The Mac sends a frame
  as its display shows it, and what a window is given during one refresh is
  on the glass at the end of the next. The odd frame makes it in one.
  Apple's Screen Sharing measures two on the same Mac.
- **Leave the Mac alone while it measures**, with nothing else drawing, and
  keep it awake: `caffeinate -d` in another terminal. A screen saver ends a
  run without saying so.
- **The session opens behind the library window**, which hides most of its
  picture. The block is at the screen's top left, so its copy is at the
  picture's top left and stays in view. Check `the copy is at` on a display
  of another size.
- **High Performance needs `OPENSCREENS_RESOLUTION=remote`** when a Mac is
  connected to itself. With a desktop made to fit the window the Mac resizes
  the display it is being read from.
- **Sound does not flow to the same Mac**, so nothing here says how well
  the picture keeps time with it.
- **It is one Mac.** There is no network between the two ends, so nothing
  here says what a slow or lossy one does.
- Builds are the Debug configuration, which has the scripted launches,
  compiled with the optimizer on. A session gets a library and settings of
  its own in the run's directory, never the ones you use the app with.
- The password goes to the app in its environment, the way
  [its scripted launches](../../Packages/OpenScreensKit/Sources/OpenScreensUI/App/DebugAutomation.swift)
  take it. `GLASS_BENCH_USER` names another account than yours.

## The time to the first picture

```sh
scripts/glass-bench/bench.sh startup now first-1 highPerformance OPENSCREENS_RESOLUTION=remote
```

starts the meter, then the app with the address to open, and says how long
after that the first picture of the other screen was on the glass.

## Apple's Screen Sharing, measured the same way

Screen Sharing will not open the Mac it runs on, but it will open
`127.0.0.1` at another port:

```sh
scripts/glass-bench/bench.sh forward              # leave this running
scripts/glass-bench/bench.sh apple apple-1 scroll 16
```

Its window opens over the stimulus, at any size it was left at. Make it
smaller by its right edge and drag it beside the stimulus before the meter
starts; the warm-up is 85 seconds for that, and `GLASS_BENCH_WARMUP`
changes it. A run in which the meter found no copy says so. Through the
forwarder Screen Sharing connects in its Standard mode: its High
Performance mode could not be started this way and has not been measured.

## Colours

```sh
scripts/glass-bench/bench.sh chart now chart-1 OPENSCREENS_RESOLUTION=remote
scripts/glass-bench/colours.py ~/glass-bench/runs/chart-1/screen.png \
    ~/glass-bench/runs/chart-1/chart.out 1080.0,454.0,0.3718
```

**ColorChart** shows twelve colours twice, once said to be sRGB and once
Display P3, and prints where each patch is. `chart` opens a session that
shows it and takes a picture of the screen, and `colours.py` compares each
patch with its copy; the last argument is the `the copy is at` line of a
run with the same windows. The terminal has to be allowed to record the
screen, and `colours.py` needs Pillow.

To see what a display that shows more than sRGB would show, without having
one, give the display the Display P3 profile under System Settings ›
Displays for the length of the run, and put it back afterwards.
