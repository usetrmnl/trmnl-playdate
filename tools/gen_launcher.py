#!/usr/bin/env python3
"""Generates placeholder launcher assets (Source/launcher/) for the Playdate app.

Draws the TRMNL logo mark with the same geometry as Source/spinner.lua so the
launcher animations match the in-app spinner. Requires Pillow.

    python3 tools/gen_launcher.py
"""
import math
import os
import shutil

from PIL import Image, ImageDraw, ImageFont

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Source", "launcher")
SS = 4  # supersampling factor for cleaner 1-bit edges

COUNT, RADIUS, RECT_W, RECT_H, TILT, START_ANGLE = 7, 0.33, 0.277, 0.137, 135, -112
PULSE_OUT_FRAMES, PULSE_BACK_FRAMES, PULSE_MAX = 3, 22, 1.9


def font(size):
    for path in (
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf",
        "/System/Library/Fonts/Supplemental/Arial.ttf",
        "/Library/Fonts/Arial Bold.ttf",
    ):
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    return ImageFont.load_default()


class Canvas:
    """Grayscale canvas drawn at SS x resolution, thresholded to 1-bit on save."""

    def __init__(self, w, h, black_bg=False):
        self.w, self.h, self.black_bg = w, h, black_bg
        self.im = Image.new("L", (w * SS, h * SS), 0 if black_bg else 255)
        self.draw = ImageDraw.Draw(self.im)
        self.ink = 255 if black_bg else 0

    def mark(self, cx, cy, size, angle=0.0, radius_scale=1.0):
        r = size * RADIUS * radius_scale
        hw, hh = size * RECT_W / 2, size * RECT_H / 2
        for i in range(COUNT):
            spoke = math.radians(START_ANGLE + angle + i * 360 / COUNT)
            px, py = cx + r * math.cos(spoke), cy + r * math.sin(spoke)
            o = spoke + math.radians(TILT)
            c, s = math.cos(o), math.sin(o)
            pts = [
                (px + (-hw * c + hh * s), py + (-hw * s - hh * c)),
                (px + (hw * c + hh * s), py + (hw * s - hh * c)),
                (px + (hw * c - hh * s), py + (hw * s + hh * c)),
                (px + (-hw * c - hh * s), py + (-hw * s + hh * c)),
            ]
            self.draw.polygon([(x * SS, y * SS) for x, y in pts], fill=self.ink)

    def text(self, x, y, s, size, anchor="la"):
        self.draw.text((x * SS, y * SS), s, fill=self.ink, font=font(size * SS), anchor=anchor)

    def save(self, path):
        small = self.im.resize((self.w, self.h), Image.LANCZOS)
        bw = small.point(lambda v: 255 if v >= 128 else 0).convert("1")
        os.makedirs(os.path.dirname(path), exist_ok=True)
        bw.save(path)


def pulse_scale(frame, pulse_max=PULSE_MAX):
    """Radius multiplier for an animation frame: quick pulse out, slow slide back."""
    if frame < PULSE_OUT_FRAMES:
        p = (frame + 1) / PULSE_OUT_FRAMES
        return 1 + (pulse_max - 1) * (1 - (1 - p) ** 3)
    f = frame - PULSE_OUT_FRAMES
    if f < PULSE_BACK_FRAMES:
        p = (f + 1) / PULSE_BACK_FRAMES
        return pulse_max - (pulse_max - 1) * (p * p * (3 - 2 * p))
    return 1.0


def card(black_bg=False):
    c = Canvas(350, 155, black_bg)
    c.mark(80, 77, 110)
    c.text(160, 62, "TRMNL", 44, anchor="lm")
    c.text(162, 104, "for Playdate", 18, anchor="lm")
    return c


def main():
    if os.path.isdir(OUT):
        shutil.rmtree(OUT)

    card().save(os.path.join(OUT, "card.png"))
    card(black_bg=True).save(os.path.join(OUT, "card-pressed.png"))

    frames = 40  # 2 s at 20 fps; rotation covers one 7-fold period so it loops cleanly
    for i in range(frames):
        c = Canvas(350, 155)
        # Smaller pulse than the in-app spinner so the mark stays inside the card.
        c.mark(80, 77, 110, angle=i * (360 / COUNT) / frames, radius_scale=pulse_scale(i, 1.45))
        c.text(160, 62, "TRMNL", 44, anchor="lm")
        c.text(162, 104, "for Playdate", 18, anchor="lm")
        c.save(os.path.join(OUT, "card-highlighted", f"{i + 1}.png"))

    icon = Canvas(32, 32)
    icon.mark(16, 16, 30)
    icon.save(os.path.join(OUT, "icon.png"))
    icon = Canvas(32, 32, black_bg=True)
    icon.mark(16, 16, 30)
    icon.save(os.path.join(OUT, "icon-pressed.png"))
    for i in range(16):
        c = Canvas(32, 32)
        c.mark(16, 16, 30, angle=i * (360 / COUNT) / 16)
        c.save(os.path.join(OUT, "icon-highlighted", f"{i + 1}.png"))

    launch = Canvas(400, 240)
    launch.mark(200, 100, 96)
    launch.text(200, 176, "TRMNL", 22, anchor="mm")
    launch.save(os.path.join(OUT, "launchImage.png"))

    wrap = Canvas(400, 240)
    step = 50
    for row, y in enumerate(range(-10, 260, step)):
        offset = step // 2 if row % 2 else 0
        for x in range(-10 + offset, 420, step):
            wrap.mark(x, y, 26, angle=(row * 15) % 360)
    wrap.save(os.path.join(OUT, "wrapping-pattern.png"))

    print("wrote launcher assets to", OUT)


if __name__ == "__main__":
    main()
