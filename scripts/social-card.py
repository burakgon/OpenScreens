#!/usr/bin/env python3
"""Draws the card a link to the project shows where it is shared.

    python3 scripts/social-card.py [docs/images/social-preview.png]

The card is 1280 by 640, the size GitHub asks for a repository's social
preview: the icon, the name, what the project is, and the read-me's first
picture. It is drawn with rsvg-convert and set in Inter, so both have to be
installed. GitHub has no way to set the picture from here; it is uploaded
by hand under the repository's Settings, General, Social preview.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
IMAGES = ROOT / "docs" / "images"

CARD = """<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="1280" height="640"
     viewBox="0 0 1280 640" font-family="Inter, 'Noto Sans', Helvetica, Arial, sans-serif">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#0b0f17"/>
      <stop offset="1" stop-color="#151b26"/>
    </linearGradient>
    <radialGradient id="glow" cx="0.78" cy="0.45" r="0.55">
      <stop offset="0" stop-color="#7c4dff" stop-opacity="0.34"/>
      <stop offset="0.6" stop-color="#e0527a" stop-opacity="0.10"/>
      <stop offset="1" stop-color="#0b0f17" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <rect width="1280" height="640" fill="url(#bg)"/>
  <rect width="1280" height="640" fill="url(#glow)"/>
  <image xlink:href="{hero}" x="648" y="131.3" width="620" height="377.4"/>
  <image xlink:href="{icon}" x="68" y="92" width="132" height="132"/>
  <text x="72" y="312" font-size="78" font-weight="700" fill="#ffffff" letter-spacing="-1.5">OpenScreens</text>
  <text x="74" y="364" font-size="26.5" font-weight="500" fill="#d0d7de">Remote desktop for Mac, iPhone and iPad.</text>
  <text x="74" y="402" font-size="26.5" font-weight="500" fill="#d0d7de">Open source.</text>
  <text x="74" y="486" font-size="21" fill="#8b949e">Macs in High Performance, with sound</text>
  <text x="74" y="516" font-size="21" fill="#8b949e">Windows over Remote Desktop</text>
  <text x="74" y="546" font-size="21" fill="#8b949e">Linux and Raspberry Pi over VNC</text>
</svg>
"""


def main():
    out = Path(sys.argv[1] if len(sys.argv) > 1 else IMAGES / "social-preview.png")
    # rsvg-convert only reads pictures that lie beside the drawing or below it.
    with tempfile.NamedTemporaryFile("w", suffix=".svg", dir=IMAGES, delete=True) as drawing:
        drawing.write(CARD.format(hero="hero.png", icon="icon.png"))
        drawing.flush()
        subprocess.run(["rsvg-convert", drawing.name, "-o", str(out)], check=True)
    print(out)


if __name__ == "__main__":
    main()
