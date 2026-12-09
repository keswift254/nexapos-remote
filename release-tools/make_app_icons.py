"""Makes every app icon from the NexaPOS logo (branding/nexapos-logo.png), so all versions share one look.

The owner, 2026-12-10: the logo's mark (the N with its orange swoosh and the till with its receipt) for the big icons;
the N alone at 16-48 px, where the till becomes a blur. Run from the repository root:  python release-tools/make_app_icons.py
Writes Android (legacy + adaptive), iOS, web (favicon, PWA, maskable) and the Windows .ico (also the installers' icon).
"""

import io
import struct
from pathlib import Path

from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
LOGO = Image.open(ROOT / "branding" / "nexapos-logo.png").convert("RGB")

# Where the parts are in the logo (1536 x 1024): the mark above the word NEXAPOS, and the N with its swoosh only
# (everything right of a line along the till's left edge is the till).
MARK_BOX = (226, 75, 1340, 536)
N_CUT = [(812, 560), (812, 400), (868, 385), (960, 215), (990, 120), (1100, 0), (1100, 560)]
SMALL = 48  # this size and below use the N alone


def _ink_box(img: Image.Image):
    px = img.load()
    w, h = img.size
    xs, ys = [], []
    for y in range(h):
        for x in range(w):
            if min(px[x, y]) < 236:
                xs.append(x)
                ys.append(y)
    return min(xs), min(ys), max(xs) + 1, max(ys) + 1


def _full_mark() -> Image.Image:
    return LOGO.crop(MARK_BOX)


def _n_only() -> Image.Image:
    part = LOGO.crop((0, 0, 1100, 560)).copy()
    keep = Image.new("L", part.size, 255)
    ImageDraw.Draw(keep).polygon(N_CUT, fill=0)
    part = Image.composite(part, Image.new("RGB", part.size, "white"), keep)
    # the pale shadow under the letters goes too
    part = part.point(lambda v: v)  # copy
    px = part.load()
    for y in range(part.size[1]):
        for x in range(part.size[0]):
            if min(px[x, y]) > 200:
                px[x, y] = (255, 255, 255)
    return part.crop(_ink_box(part))


FULL = _full_mark()
NONLY = _n_only()


def mark_for(px: int) -> Image.Image:
    return NONLY if px <= SMALL else FULL


def square(px: int, fill: float, radius: float = 0.0, mark: Image.Image | None = None) -> Image.Image:
    """A white square (rounded by [radius] of its size, transparent outside) with the mark [fill] of its width."""
    mark = mark or mark_for(px)
    big = max(px, 1024)  # draw large, then scale down once: crisper small icons
    canvas = Image.new("RGBA", (big, big), (255, 255, 255, 255))
    w = int(big * fill)
    h = int(mark.height * w / mark.width)
    if h > big * fill:  # a mark taller than wide (never with these, but keep it inside)
        h = int(big * fill)
        w = int(mark.width * h / mark.height)
    canvas.paste(mark.resize((w, h), Image.LANCZOS), ((big - w) // 2, (big - h) // 2))
    if radius:
        mask = Image.new("L", (big, big), 0)
        ImageDraw.Draw(mask).rounded_rectangle((0, 0, big - 1, big - 1), radius=int(big * radius), fill=255)
        canvas.putalpha(mask)
    return canvas.resize((px, px), Image.LANCZOS)


def save(img: Image.Image, rel: str, opaque: bool = False):
    path = ROOT / rel
    path.parent.mkdir(parents=True, exist_ok=True)
    if opaque:
        flat = Image.new("RGB", img.size, (255, 255, 255))
        flat.paste(img, (0, 0), img)
        img = flat
    img.save(path, optimize=True)
    print(f"{rel} {img.size[0]}x{img.size[1]}")


def small_fill(px: int) -> float:
    return 0.92 if px <= 24 else 0.86


def android():
    res = "android/app/src/main/res"
    for density, px in {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}.items():
        # older Android shows this as it is: a rounded white tile
        save(square(px, 0.86, radius=0.22, mark=FULL), f"{res}/mipmap-{density}/ic_launcher.png")
        # Android 8+: the adaptive icon's foreground (108 dp, only the middle 66 dp is sure to show)
        fg = square(px * 108 // 48, 0.56, mark=FULL)
        save(fg, f"{res}/mipmap-{density}/ic_launcher_foreground.png")
    (ROOT / f"{res}/mipmap-anydpi-v26").mkdir(parents=True, exist_ok=True)
    (ROOT / f"{res}/mipmap-anydpi-v26/ic_launcher.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@color/ic_launcher_background"/>\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n'
        "</adaptive-icon>\n",
        encoding="utf-8",
    )
    (ROOT / f"{res}/values/ic_launcher_background.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
        '    <color name="ic_launcher_background">#FFFFFF</color>\n</resources>\n',
        encoding="utf-8",
    )


def ios():
    import json

    folder = "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    contents = json.loads((ROOT / folder / "Contents.json").read_text(encoding="utf-8"))
    done = set()
    for image in contents["images"]:
        name = image["filename"]
        if name in done:
            continue
        done.add(name)
        px = round(float(image["size"].split("x")[0]) * int(image["scale"][0]))
        # iOS rounds the corners itself and wants no transparency
        save(square(px, small_fill(px) if px <= SMALL else 0.86), f"{folder}/{name}", opaque=True)


def web():
    save(square(16, 0.92, radius=0.2), "web/favicon.png")
    for px in (192, 512):
        # also the iPhone home screen icon (apple-touch-icon): square and opaque, iOS rounds it
        save(square(px, 0.86), f"web/icons/Icon-{px}.png", opaque=True)
        # maskable: anything outside the middle 80% may be cut off
        save(square(px, 0.70), f"web/icons/Icon-maskable-{px}.png", opaque=True)


def windows_ico():
    entries = []
    for px in (16, 20, 24, 32, 40, 48, 64, 96, 128, 256):
        img = square(px, small_fill(px) if px <= SMALL else 0.88, radius=0.18 if px > 24 else 0.12)
        buf = io.BytesIO()
        img.save(buf, format="PNG", optimize=True)
        entries.append((px, buf.getvalue()))
    header = struct.pack("<HHH", 0, 1, len(entries))
    offset = 6 + 16 * len(entries)
    directory, data = b"", b""
    for px, png in entries:
        size = 0 if px >= 256 else px
        directory += struct.pack("<BBBBHHII", size, size, 0, 0, 1, 32, len(png), offset + len(data))
        data += png
    path = ROOT / "windows/runner/resources/app_icon.ico"
    path.write_bytes(header + directory + data)
    print(f"windows/runner/resources/app_icon.ico {len(entries)} sizes")


if __name__ == "__main__":
    android()
    ios()
    web()
    windows_ico()
