#!/usr/bin/env python3
"""Draw the Mac host's app icon and the installer window's background.

    python3 host/installer/render.py        (needs Pillow; iconutil is part of macOS)

Writes AppIcon.icns, background.png and background@2x.png next to this file.
They are committed, so building the host does not need Pillow; run this again
only to change how they look. Colours and typefaces are the brand's: the same
ones the apps and unafk.app use.
"""
import pathlib
import subprocess
import tempfile

from PIL import Image, ImageDraw, ImageFont

HERE = pathlib.Path(__file__).parent
FONTS = HERE.parent.parent / "shared/src/main/assets/fonts"
BG, INK, TEXT, MUTED, ACCENT, LINE = "#121212", "#161616", "#EDEDEA", "#8E8E8A", "#FF5C1A", "#242424"
# Finder writes the icon names in black or white depending on the Mac's
# appearance, so they sit on a tray that both can be read on.
TRAY = "#7C7C78"


def mark(d, x, y, u, fg, light=ACCENT):
    """The unafk mark on a 16-unit grid: a screen, its stand and its light."""
    d.rounded_rectangle([x + 1.75 * u, y + 2.75 * u, x + 14.25 * u, y + 11.25 * u], radius=1.5 * u, outline=fg, width=round(1.5 * u))
    d.rectangle([x + 5 * u, y + 13.5 * u, x + 11 * u, y + 15 * u], fill=fg)
    d.rectangle([x + 6 * u, y + 5 * u, x + 10 * u, y + 9 * u], fill=light)


def icon(size):
    s = 4  # supersample
    n = size * s
    img = Image.new("RGBA", (n, n), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    pad = n * 100 / 1024
    d.rounded_rectangle([pad, pad, n - pad, n - pad], radius=n * 185 / 1024, fill=INK, outline="#2F2F2F", width=max(1, round(n * 4 / 1024)))
    u = n * 34 / 1024
    mark(d, (n - 16 * u) / 2, (n - 17.75 * u) / 2, u, TEXT)
    return img.resize((size, size), Image.LANCZOS)


def spaced(d, xy, s, font, fill, tracking, anchor_right=False):
    width = sum(d.textlength(c, font=font) + tracking for c in s) - tracking
    x, y = xy
    if anchor_right:
        x -= width
    for c in s:
        d.text((x, y), c, font=font, fill=fill)
        x += d.textlength(c, font=font) + tracking


def background(scale):
    # 660 x 400 points, plus the strip Finder hides behind the title bar.
    W, H = 660, 428
    img = Image.new("RGB", (W * scale, H * scale), BG)
    d = ImageDraw.Draw(img)
    p = lambda v: round(v * scale)
    sans = lambda size: ImageFont.truetype(str(FONTS / "intertight.ttf"), p(size))
    mono = lambda size: ImageFont.truetype(str(FONTS / "plexmono.ttf"), p(size))
    try:
        medium = sans(22)
        medium.set_variation_by_axes([500])
    except Exception:
        medium = sans(22)

    # Top: what this is and the one thing to do. Nothing that matters is at
    # the bottom, where Finder's own bars cover the picture if they are on.
    mark(d, p(32), p(22), p(1.25), TEXT)
    d.text((p(60), p(20)), "unafk host", font=medium, fill=TEXT)
    d.text((p(32), p(58)), "Drag it to Applications, then open it.", font=sans(13.5), fill="#B9B9B5")
    spaced(d, (p(628), p(29)), "FOR YOUR MAC", mono(10), MUTED, p(1.8), anchor_right=True)

    # The tray the two icons sit on, with the way to go between them.
    d.rectangle([0, p(96), p(W), p(282)], fill=TRAY)
    ax0, ax1, ay = p(268), p(392), p(176)
    d.line([ax0, ay, ax1 - p(2), ay], fill=ACCENT, width=p(3))
    d.polygon([(ax1, ay), (ax1 - p(13), ay - p(9)), (ax1 - p(13), ay + p(9))], fill=ACCENT)

    spaced(d, (p(32), p(306)), "LIVES IN THE MENU BAR  ·  UPDATES BY ITSELF  ·  UNAFK.APP", mono(9.5), MUTED, p(1.4))
    return img


def main():
    with tempfile.TemporaryDirectory() as tmp:
        iconset = pathlib.Path(tmp) / "AppIcon.iconset"
        iconset.mkdir()
        for size in (16, 32, 128, 256, 512):
            icon(size).save(iconset / f"icon_{size}x{size}.png")
            icon(size * 2).save(iconset / f"icon_{size}x{size}@2x.png")
        subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(HERE / "AppIcon.icns")], check=True)
    background(1).save(HERE / "background.png", dpi=(72, 72))
    background(2).save(HERE / "background@2x.png", dpi=(144, 144))


if __name__ == "__main__":
    main()
