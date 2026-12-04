#!/usr/bin/env python3
"""Draws the installer window's background (660x400 points) at 1x and 2x.

Run it again after changing the look: python3 scripts/dmg/make-background.py
Needs Pillow and the Inter font. The PNGs it writes are committed, so building a DMG doesn't.
"""
import math, os, sys
from PIL import Image, ImageDraw, ImageFont

W, H = 660, 400
APP_X, APPS_X, ICON_Y = 180, 480, 154   # icon centres; settings.py places the icons to match
HERE = os.path.dirname(os.path.abspath(__file__))

def font(size):
    for path in ("/usr/share/fonts/opentype/inter/InterDisplay-ExtraBold.otf",
                 "/Library/Fonts/InterDisplay-ExtraBold.otf",
                 "/System/Library/Fonts/SFNSRounded.ttf", "/System/Library/Fonts/Helvetica.ttc"):
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    sys.exit("No usable font found")

FRAME = (37, 99, 235)      # Kite blue
CARD = (252, 250, 242)     # warm paper
INK = (37, 99, 235)

def draw(scale):
    w, h = W * scale, H * scale
    image = Image.new("RGB", (w, h), FRAME)
    d = ImageDraw.Draw(image)
    # A paper card holds the two icons; the instruction sits on the blue below it.
    d.rounded_rectangle([34 * scale, 28 * scale, (W - 34) * scale, 292 * scale], radius=22 * scale, fill=CARD)

    # A hand-drawn wavy arrow from the app to Applications.
    x0, x1, y = (APP_X + 92) * scale, (APPS_X - 96) * scale, ICON_Y * scale
    points = []
    for i in range(201):
        t = i / 200
        points.append((x0 + (x1 - x0) * t, y + 5 * scale * math.sin(t * math.pi * 10) * (1 - t ** 8)))
    width = 3.5 * scale
    d.line(points, fill=INK, width=round(width), joint="curve")
    for px_, py_ in (points[0], points[-1]):
        d.ellipse([px_ - width / 2, py_ - width / 2, px_ + width / 2, py_ + width / 2], fill=INK)
    tip = (x1 + 2 * scale, y)
    for dy in (-12, 12):
        end = (tip[0] - 13 * scale, tip[1] + dy * scale)
        d.line([tip, end], fill=INK, width=round(width))
        d.ellipse([end[0] - width / 2, end[1] - width / 2, end[0] + width / 2, end[1] + width / 2], fill=INK)
    d.ellipse([tip[0] - width / 2, tip[1] - width / 2, tip[0] + width / 2, tip[1] + width / 2], fill=INK)

    title = font(27 * scale)
    text = "Drag Kite to Applications"
    tw = d.textlength(text, font=title)
    # Kept clear of the bottom edge: Finder's path bar covers it for people who show one.
    d.text(((w - tw) / 2, 330 * scale), text, font=title, fill=(255, 255, 255), anchor="lm")

    # A little grain, as on Kite's themes.
    noise = Image.effect_noise((w, h), 10).convert("L")
    return Image.blend(image, Image.merge("RGB", (noise, noise, noise)), 0.03)

# Drawn at twice the size and scaled down, which smooths the arrow's edges.
for scale, name in ((1, "background.png"), (2, "background@2x.png")):
    draw(scale * 2).resize((W * scale, H * scale), Image.LANCZOS).save(os.path.join(HERE, name), dpi=(72 * scale, 72 * scale))
