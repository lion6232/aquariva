from pathlib import Path
from PIL import Image, ImageDraw, ImageFilter, ImageChops
from rembg import remove

OUT = Path("public/assets/aquariva-ui")
OUT.mkdir(parents=True, exist_ok=True)

# Generate a true-alpha bottle cutout from the currently installed artwork.
source_bottles = Image.open(OUT / "bottles.webp").convert("RGBA")
bottles = remove(source_bottles).convert("RGBA")
alpha = bottles.getchannel("A").filter(ImageFilter.MedianFilter(3)).filter(ImageFilter.GaussianBlur(0.45))
alpha = alpha.point(lambda value: 0 if value < 10 else value)
bottles.putalpha(alpha)
bbox = bottles.getchannel("A").getbbox()
if bbox:
    bottles = bottles.crop(bbox)
bottles.save(OUT / "bottles-transparent.png", optimize=True)

# Keep the supplied logo cutout when it already exists; otherwise remove its background.
if not (OUT / "brand-transparent.png").exists():
    logo = remove(Image.open(OUT / "brand.webp").convert("RGB")).convert("RGBA")
    a = logo.getchannel("A").point(lambda v: 0 if v < 24 else v)
    logo.putalpha(a)
    bbox = logo.getchannel("A").getbbox()
    if bbox:
        logo = logo.crop(bbox)
    logo.save(OUT / "brand-transparent.png", optimize=True)

# Clean the supplied transparent reward artwork without changing its main composition.
banner = Image.open(OUT / "daily-reward-transparent.png").convert("RGBA")
w, h = banner.size
mask = Image.new("L", (w, h), 255)
draw = ImageDraw.Draw(mask)
draw.rectangle((int(w * 0.29), int(h * 0.70), w, h), fill=0)
banner.putalpha(ImageChops.multiply(banner.getchannel("A"), mask))
bbox = banner.getchannel("A").getbbox()
if bbox:
    banner = banner.crop(bbox)
banner.save(OUT / "daily-reward-clean.png", optimize=True)

for name in ("bottles-transparent.png", "brand-transparent.png", "daily-reward-clean.png"):
    im = Image.open(OUT / name).convert("RGBA")
    print(name, im.size, "alpha extrema:", im.getchannel("A").getextrema())
