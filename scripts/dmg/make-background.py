#!/usr/bin/env python3
"""Draws the installer window's background (660x400 points) at 1x and 2x.

Run it again after changing the look: python3 scripts/dmg/make-background.py
Needs Pillow and the Inter font. The PNGs it writes are committed, so building a DMG doesn't.
"""
import math, os, random, sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont

W, H = 660, 400
APP_X, APPS_X, ICON_Y = 170, 490, 190   # icon centres; settings.py places the icons to match
HERE = os.path.dirname(os.path.abspath(__file__))

def font(size):
    for path in ("/usr/share/fonts/opentype/inter/InterDisplay-Medium.otf",
                 "/Library/Fonts/InterDisplay-Medium.otf",
                 "/System/Library/Fonts/SFNSRounded.ttf", "/System/Library/Fonts/Helvetica.ttc"):
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    sys.exit("No usable font found")

def mix(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))

def draw(scale):
    w, h = W * scale, H * scale
    # A soft sky: light at the top left, deeper blue toward the bottom right, with two glows.
    top, bottom = (132, 196, 250), (58, 118, 226)
    image = Image.new("RGB", (w, h))
    px = image.load()
    for y in range(h):
        for x in range(w):
            t = 0.62 * y / h + 0.38 * x / w
            px[x, y] = mix(top, bottom, t)
    glow = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    g = ImageDraw.Draw(glow)
    g.ellipse([-120 * scale, -160 * scale, 300 * scale, 200 * scale], fill=(255, 255, 255, 70))
    g.ellipse([400 * scale, 220 * scale, 800 * scale, 560 * scale], fill=(64, 224, 208, 60))
    glow = glow.filter(ImageFilter.GaussianBlur(70 * scale))
    image = Image.alpha_composite(image.convert("RGBA"), glow)

    layer = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    # Soft plates under each icon so the labels read in light and dark appearance.
    for cx in (APP_X, APPS_X):
        d.rounded_rectangle([(cx - 82) * scale, (ICON_Y - 82) * scale, (cx + 82) * scale, (ICON_Y + 96) * scale],
                            radius=28 * scale, fill=(255, 255, 255, 46), outline=(255, 255, 255, 70), width=scale)
    # The arrow: an arc from the app to Applications, with a head.
    x0, x1, lift = (APP_X + 100) * scale, (APPS_X - 100) * scale, 26 * scale
    points = []
    for i in range(101):
        t = i / 100
        points.append((x0 + (x1 - x0) * t, ICON_Y * scale - lift * math.sin(math.pi * t)))
    d.line(points[:95], fill=(255, 255, 255, 235), width=4 * scale, joint="curve")
    (ax, ay), (bx, by) = points[92], points[100]
    angle = math.atan2(by - ay, bx - ax)
    size = 15 * scale
    head = [(bx + size * 0.5 * math.cos(angle), by + size * 0.5 * math.sin(angle))]
    for side in (2.5, -2.5):
        head.append((bx + size * math.cos(angle + side), by + size * math.sin(angle + side)))
    d.polygon(head, fill=(255, 255, 255, 240))

    title = font(22 * scale)
    text = "Drag Kite to Applications"
    tw = d.textlength(text, font=title)
    d.text(((w - tw) / 2, 318 * scale), text, font=title, fill=(255, 255, 255, 245))
    small = font(12 * scale)
    text = "Then open it from your Applications folder"
    tw = d.textlength(text, font=small)
    d.text(((w - tw) / 2, 350 * scale), text, font=small, fill=(255, 255, 255, 190))
    image = Image.alpha_composite(image, layer).convert("RGB")

    # A little grain so the gradient doesn't band.
    random.seed(7)
    noise = Image.effect_noise((w, h), 9).convert("L")
    image = Image.blend(image, Image.merge("RGB", (noise, noise, noise)), 0.035)
    return image

# Drawn at twice the size and scaled down, which smooths the arrow's edges.
for scale, name in ((1, "background.png"), (2, "background@2x.png")):
    draw(scale * 2).resize((W * scale, H * scale), Image.LANCZOS).save(os.path.join(HERE, name), dpi=(72 * scale, 72 * scale))
