# How fast it is

What a session costs and what it shows, measured on the display itself, and
how that was measured. Every number here can be measured again with
[the glass bench](../scripts/glass-bench/README.md), which is in this
repository for that.

## What was measured, and on what

A Mac mini (M4, 16 GB, macOS 27.2.1) with one display of 3440 by 1440 at
50 Hz, connected to itself. A window on its screen draws, in a pattern a
program can read, when each of its frames is due; the session shows that
window again; and a meter reads both out of every picture the display
shows. So a frame counts as shown when it was on the glass, and its delay
is counted in the display's own refreshes, which are 20 ms here.

Three loads: a **still desktop** where only a small block changes,
**scrolling** code, and a **moving picture** that changes most of a
1000 by 900 window on every frame. Sixteen seconds each, the builds
measured one after the other on the same day. Where two figures are given
they are the lowest and the highest of the runs.

1.4.0 is the work that followed 1.3.0, and both were measured in December
2026.

## Standard, with a Mac

Standard is what every Mac speaks, Intel ones included, and what a session
falls back to when High Performance cannot be had.

| | 1.3.0 | 1.4.0 | Apple's Screen Sharing |
|---|---|---|---|
| **A still desktop** | | | |
| Frames shown | 59–61% | 96–99% | 84–90% |
| Refreshes showing two frames at once | 37–38% | 0.4–2.1% | 10–16% |
| The app, of one processor core | 73% | 28–32% | |
| **Scrolling** | | | |
| Frames shown | 84–86% | 95–97% | 91–94% |
| Refreshes showing two frames at once | 6–7% | 0.2–0.5% | 6–9% |
| Frames three refreshes late, not two | 25–29% | 1–2% | none |
| The app, of one processor core | 98% | 46–47% | |
| **A moving picture** | | | |
| Frames shown | 70–72% | 98–99% | 87–90% |
| Refreshes showing two frames at once | 25–27% | 0–0.5% | 9–12% |
| The app, of one processor core | 83% | 47–49% | |

Nearly every frame that was shown was shown two refreshes after the Mac
drew it, in all three columns. Scrolling in 1.3.0 is the exception, in the
row above.

A Mac sends a frame of Standard in pieces, a dozen or so messages one after
the other. 1.3.0 showed the picture whenever a message had arrived and a
sixtieth of a second had passed, which was mostly in the middle of a frame:
the top of one and the bottom of the one before. It now knows where a frame
ends, shows it then, and draws only what changed, on a layer of its own and
off the main thread.

Apple's Screen Sharing was measured the same way, on the same Mac and the
same day, in its Standard mode. Its window was larger than the app's, 0.41
to 0.51 of the screen's size against 0.36, so its processor use, 38 to 52%
of a core, is not set beside the app's.

## High Performance

HEVC video from an Apple silicon Mac, at the display's fifty frames a
second.

| | 1.3.0 | 1.4.0 |
|---|---|---|
| Frames shown, all three loads | 99.8% | 99.6–99.8% |
| Refreshes late | 2 | 2 |
| **The app, of one processor core** | | |
| A still desktop | 48% | 19% |
| Scrolling | 51% | 21% |
| A moving picture | 53% | 22% |

1.3.0 drew every decoded picture twice more before it was shown, once into
another pixel format and once into the surface that went to the screen. A
picture now goes to the screen as the decoder made it. The rest is what is
done for each packet, of which a moving picture is some two thousand a
second: checking and deciphering one took 2.03 µs and takes 0.83.

A desktop of more than 4K comes as four bands, which are stitched into one
picture. That could be measured only by asking this desktop to be sent that
way: the app's 59 to 69% of a core became 32 to 41%, with the same frames
shown.

**The colours are the Mac's now.** The first of those two drawings read the
Mac's Display P3 numbers as sRGB and the second believed it, so everything
that was not grey was shown more vivid than it is: an orange of 200, 100,
50 as 215, 91, 29. Largest difference from what the screen itself shows, of
255, over twelve colours:

| | 1.3.0 | 1.4.0 |
|---|---|---|
| The display's own profile, colours that are not at full strength | 40 | 2 |
| The display said to be Display P3 | 117 | 2 |

Sent as four bands the same two are 4 and 1.

The Mac sends eight bits a colour in Display P3. On a display that shows no
more than sRGB, a colour at full strength can come back up to 13 off in a
part that should be nought, where 1.3.0 was 1 off: cyan as 13, 255, 254.

## The first picture

From starting the app with an address to open until the other screen is on
the glass: 1.6 seconds, in Standard and in High Performance, in 1.3.0 and
now.

## What was not measured

- **A network.** Both ends are one Mac, so nothing here says what loss or a
  slow link does, and the delay is what the two programs and the display
  add and nothing else.
- **Apple's Screen Sharing in High Performance.** It could not be made to
  open the Mac it runs on in that mode.
- **Other apps.** The bench measures any app whose window shows the screen,
  and none but Apple's was measured.
- **An iPhone or an iPad.** The Simulator shows a High Performance session
  with the picture and the colours of a Standard one, within 5 of 255 for
  colours that are not at full strength. No device was at hand, and a
  Simulator says nothing of speed.
- **A desktop that is sent as four bands unasked**, an HDR picture of ten
  bits, and a display of 60 or 120 Hz.
- **Sound**, which does not flow from a Mac to itself: whether the picture
  keeps time with it is not known from here.
- **Full Quality with a Mac.** The Mac sends one piece of the screen for
  every request and answers about fifty requests a second, so a change in
  many pieces takes as many fiftieths of a second to arrive. That is the
  Mac's pace and was left as it is.
- **A computer that is not a Mac.** Its frames are drawn by the same code
  as a Mac's Standard ones, and were not measured on the glass.
