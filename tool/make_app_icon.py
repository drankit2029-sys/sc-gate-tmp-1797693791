"""Draws the Study Companion brand icon and exports every platform size.

Run from the repo root: python3 tool/make_app_icon.py
The mark is drawn at 4x and downsampled, so edges stay smooth at 16 px.
"""

from __future__ import annotations

import json
import math
import os

from PIL import Image, ImageDraw

BG = (47, 42, 102)  # deep indigo (#2F2A66)
PAGE = (255, 255, 255)
PAGE_SHADE = (217, 214, 238)
SPARK = (245, 184, 76)  # amber (#F5B84C)

SUPERSAMPLE = 4
BASE = 1024


def _star(draw: ImageDraw.ImageDraw, cx: int, cy: int, outer: int, inner: int,
          fill) -> None:
    points = []
    for i in range(8):
        radius = outer if i % 2 == 0 else inner
        rad = math.radians(i * 45.0)
        points.append((cx + radius * math.cos(rad), cy + radius * math.sin(rad)))
    draw.polygon(points, fill=fill)


def draw_master() -> Image.Image:
    size = BASE * SUPERSAMPLE
    img = Image.new("RGB", (size, size), BG)
    draw = ImageDraw.Draw(img)

    def p(x: float, y: float) -> tuple[float, float]:
        return (x * SUPERSAMPLE, y * SUPERSAMPLE)

    # Under-pages: a soft lavender slab a few pixels below the white ones,
    # so the book reads as a stack even at small sizes.
    draw.polygon([p(220, 448), p(492, 410), p(492, 690), p(220, 728)],
                 fill=PAGE_SHADE)
    draw.polygon([p(532, 410), p(804, 448), p(804, 728), p(532, 690)],
                 fill=PAGE_SHADE)
    # White pages.
    draw.polygon([p(220, 430), p(492, 392), p(492, 672), p(220, 710)],
                 fill=PAGE)
    draw.polygon([p(532, 392), p(804, 430), p(804, 710), p(532, 672)],
                 fill=PAGE)
    # A thin shaded rule on each page suggests text lines without noise.
    rule = (196, 192, 224)
    for offset in (90, 150, 210):
        draw.polygon(
            [p(268, 470 + offset), p(444, 448 + offset),
             p(444, 466 + offset), p(268, 488 + offset)],
            fill=rule,
        )
        draw.polygon(
            [p(580, 448 + offset), p(756, 470 + offset),
             p(756, 488 + offset), p(580, 466 + offset)],
            fill=rule,
        )
    _star(draw, 512 * SUPERSAMPLE, 292 * SUPERSAMPLE,
          70 * SUPERSAMPLE, 22 * SUPERSAMPLE, SPARK)
    return img.resize((BASE, BASE), Image.LANCZOS)


def rounded(img: Image.Image, radius_fraction: float = 0.22) -> Image.Image:
    size = img.size[0]
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    r = int(size * radius_fraction)
    draw.rounded_rectangle([0, 0, size - 1, size - 1], radius=r, fill=255)
    out = img.convert("RGBA")
    out.putalpha(mask)
    return out


def save_resized(master: Image.Image, path: str, size: int, *,
                 square: bool = False) -> None:
    img = master.resize((size, size), Image.LANCZOS)
    # Square sets (iOS) must be opaque: the OS applies its own mask. Rounded
    # sets (Android, macOS) keep the transparent corners.
    img = img.convert("RGB") if square else rounded(img)
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    img.save(path)
    print("wrote", path, size)


def main() -> None:
    master = draw_master()
    master.save("/tmp/opencode/brand/icon_master.png")

    # iOS: full square, no alpha (the OS applies the mask).
    ios = "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    contents = json.load(open(os.path.join(ios, "Contents.json")))
    for entry in contents["images"]:
        name = entry.get("filename")
        if not name:
            continue
        base = float(entry["size"].split("x")[0])
        scale = int(entry["scale"][0])
        save_resized(master, os.path.join(ios, name), int(round(base * scale)),
                     square=True)

    # macOS: rounded like the other desktop icons in the set.
    macos = "macos/Runner/Assets.xcassets/AppIcon.appiconset"
    contents = json.load(open(os.path.join(macos, "Contents.json")))
    for entry in contents["images"]:
        name = entry.get("filename")
        if not name:
            continue
        base = float(entry["size"].split("x")[0])
        scale = int(entry["scale"][0])
        save_resized(master, os.path.join(macos, name), int(round(base * scale)))

    # Android legacy launcher icons.
    android = {
        "mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192,
    }
    for density, size in android.items():
        save_resized(
            master,
            f"android/app/src/main/res/mipmap-{density}/ic_launcher.png",
            size,
        )

    # Web: plain and maskable (the safe zone keeps the mark inside a circle).
    save_resized(master, "web/icons/Icon-192.png", 192)
    save_resized(master, "web/icons/Icon-512.png", 512)
    for size in (192, 512):
        canvas = Image.new("RGB", (size, size), BG)
        inner = master.resize((int(size * 0.74), int(size * 0.74)),
                              Image.LANCZOS)
        canvas.paste(inner, ((size - inner.size[0]) // 2,
                             (size - inner.size[1]) // 2))
        canvas.save(f"web/icons/Icon-maskable-{size}.png")
        print("wrote maskable", size)
    master.resize((32, 32), Image.LANCZOS).save("web/favicon.png")

    # Windows: one ICO with every size Explorer may ask for.
    master.save("windows/runner/resources/app_icon.ico",
                sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64),
                       (128, 128), (256, 256)])


if __name__ == "__main__":
    main()
