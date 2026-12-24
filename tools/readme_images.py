"""Builds the README images from simulator screenshots and one photo printed on every film.

    uv run --with pillow python3 tools/readme_images.py SHOTS PRINTS

SHOTS holds camera.png, develop.png and roll.png (`xcrun simctl io booted screenshot`); pass "-" to keep docs/app.png.
PRINTS holds one square photo developed on every film, named <place in the app's film list>_<film id>.jpg.
Writes docs/app.png, docs/films.jpg, docs/gold.jpg and docs/stocks.jpg.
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


def print_of(stock: str) -> Image.Image:
    return Image.open(next(prints.glob(f"*_{stock}.jpg"))).convert("RGB")


def title(stock: str) -> str:
    return "GOLD 200" if stock == "gold-physical" else stock.upper()


def split() -> None:
    """One photo, cut into strips that are each printed on a different film. The prints line up exactly."""
    films = ["press", "twilight", "gold-physical", "slide", "memory", "umber", "cross"]
    side, (top, bottom), band = 2000, (330, 1730), 74
    canvas = Image.new("RGB", (side, bottom - top + band), BG)
    d = ImageDraw.Draw(canvas)
    edges = [round(i * side / len(films)) for i in range(len(films) + 1)]
    for stock, a, b in zip(films, edges, edges[1:]):
        canvas.paste(print_of(stock).resize((side, side), Image.LANCZOS).crop((a, top, b, bottom)), (a, 0))
        d.text(((a + b) / 2, bottom - top + band / 2), title(stock), font=font(26, "Medium"),
               fill=AMBER if stock == "gold-physical" else INK, anchor="mm")
    for x in edges[1:-1]:
        d.line((x, 0, x, bottom - top - 1), fill=BG, width=4)
    canvas.save(OUT / "films.jpg", quality=88)


def gold() -> None:
    """The Gold look tuned by eye beside the simulation of Gold 200."""
    size, gap, band = 1000, 20, 74
    canvas = Image.new("RGB", (2 * size + gap, size + band), BG)
    d = ImageDraw.Draw(canvas)
    for i, (stock, caption) in enumerate([("gold", "GOLD, TUNED BY EYE"), ("gold-physical", "PHYSICAL GOLD, SIMULATED")]):
        x = i * (size + gap)
        canvas.paste(print_of(stock).resize((size, size), Image.LANCZOS), (x, 0))
        d.text((x + size / 2, size + band / 2), caption, font=font(28, "Medium"), fill=AMBER if i else INK, anchor="mm")
    canvas.save(OUT / "gold.jpg", quality=88)


def stocks() -> None:
    files = sorted(prints.glob("*.jpg"))
    cols, size, gap, label, margin = 9, 220, 14, 44, 40
    rows = -(-len(files) // cols)
    canvas = Image.new("RGB", (2 * margin + cols * size + (cols - 1) * gap, 2 * margin + rows * (size + label) + (rows - 1) * gap), BG)
    d = ImageDraw.Draw(canvas)
    for i, f in enumerate(files):
        x, y = margin + (i % cols) * (size + gap), margin + (i // cols) * (size + label + gap)
        photo = Image.open(f).convert("RGB")
        w = photo.width
        photo = photo.crop((round(w * 0.32), round(w * 0.2), round(w * 0.98), round(w * 0.86)))   # crane to banner
        canvas.paste(photo.resize((size, size), Image.LANCZOS), (x, y))
        stock = f.stem.split("_", 1)[1]
        d.text((x, y + size + 24), title(stock), font=font(20, "Medium"), fill=AMBER if stock == "gold-physical" else INK, anchor="lm")
    canvas.save(OUT / "stocks.jpg", quality=90)


if shots.is_dir():
    phones()
split()
gold()
stocks()
for name in ("app.png", "films.jpg", "gold.jpg", "stocks.jpg"):
    with Image.open(OUT / name) as im:
        print(name, im.size, f"{(OUT / name).stat().st_size / 1e6:.1f} MB")
