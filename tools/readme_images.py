"""Builds the README images from simulator screenshots and prints.

    uv run --with pillow python3 tools/readme_images.py SHOTS PRINTS

SHOTS holds camera.png, develop.png and roll.png (`xcrun simctl io booted screenshot`). PRINTS holds the frames
developed by launching a Debug build with -demoRoll (the app's Documents/Roll/*.jpg), named <time>_<stock>.jpg.
Writes docs/app.png and docs/stocks.jpg.
"""
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFont

shots, prints = Path(sys.argv[1]), Path(sys.argv[2])
OUT = Path(__file__).resolve().parents[1] / "docs"
BG, INK, DIM, AMBER = (18, 18, 20), (235, 235, 235), (140, 140, 145), (244, 164, 60)


def font(size: int, weight: str = "Regular") -> ImageFont.FreeTypeFont:
    f = ImageFont.truetype("/System/Library/Fonts/SFNSMono.ttf", size)
    f.set_variation_by_name(weight)
    return f


def rounded(img: Image.Image, radius: int) -> Image.Image:
    big = Image.new("L", (img.width * 4, img.height * 4), 0)
    ImageDraw.Draw(big).rounded_rectangle((0, 0, big.width - 1, big.height - 1), radius * 4, fill=255)
    mask = big.resize(img.size, Image.LANCZOS)
    out = img.convert("RGBA")
    out.putalpha(ImageChops.multiply(out.getchannel("A"), mask))
    return out


def phones() -> None:
    width, gap, rim, top = 560, 90, 12, 90
    screens = [("camera.png", "Shoot"), ("develop.png", "Develop on any film"), ("roll.png", "Keep every negative")]
    height = round(2622 * width / 1206)
    W, H = 3 * width + 2 * gap + 2 * 140, height + top + 190
    canvas = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(canvas)
    for i, (name, caption) in enumerate(screens):
        x = 140 + i * (width + gap)
        d.rounded_rectangle((x - rim, top - rim, x + width + rim, top + height + rim), 92, fill=(58, 58, 62))
        d.rounded_rectangle((x - rim + 3, top - rim + 3, x + width + rim - 3, top + height + rim - 3), 90, fill=(0, 0, 0))
        screen = rounded(Image.open(shots / name).convert("RGB").resize((width, height), Image.LANCZOS), 80)
        canvas.paste(screen, (x, top), screen)
        d.text((x + width / 2, top + height + 92), caption, font=font(33, "Medium"), fill=INK, anchor="mm")
    canvas.save(OUT / "app.png", optimize=True)


def stocks() -> None:
    files = sorted(prints.glob("*.jpg"))
    cols, w, h, gap, label, margin = 9, 200, 300, 14, 44, 40
    rows = -(-len(files) // cols)
    canvas = Image.new("RGB", (2 * margin + cols * w + (cols - 1) * gap, 2 * margin + rows * (h + label) + (rows - 1) * gap), BG)
    d = ImageDraw.Draw(canvas)
    for i, f in enumerate(files):
        x, y = margin + (i % cols) * (w + gap), margin + (i // cols) * (h + label + gap)
        img = Image.open(f).convert("RGB").resize((w, h), Image.LANCZOS)
        canvas.paste(img, (x, y))
        stock = f.stem.split("_", 1)[1]
        name = "GOLD 200" if stock == "gold-physical" else stock.upper()
        d.text((x, y + h + 24), name, font=font(20, "Medium"), fill=AMBER if stock == "gold-physical" else INK, anchor="lm")
    canvas.save(OUT / "stocks.jpg", quality=90)


phones()
stocks()
for name in ("app.png", "stocks.jpg"):
    with Image.open(OUT / name) as im:
        print(name, im.size, f"{(OUT / name).stat().st_size / 1e6:.1f} MB")
