from pathlib import Path
from PIL import Image, ImageDraw
from rembg import remove

OUT = Path("public/assets/aquariva-ui")
OUT.mkdir(parents=True, exist_ok=True)

# Logo: keep the supplied droplet and lettering, remove the blue rectangular scene.
logo = Image.open(OUT / "brand.webp").convert("RGB")
logo = remove(logo).convert("RGBA")
a = logo.getchannel("A")
# Discard faint background haze while preserving anti-aliased logo edges.
a = a.point(lambda v: 0 if v < 24 else v)
logo.putalpha(a)
bbox = logo.getchannel("A").getbbox()
if bbox:
    logo = logo.crop(bbox)
logo.save(OUT / "brand-transparent.png", optimize=True)

# Daily reward: preserve the chest and the full gold-framed label.
# Remove the unrelated seabed/reef strip below the label, which was captured
# from the concept board rather than being part of the reward banner.
banner = Image.open(OUT / "daily-reward-transparent.png").convert("RGBA")
w, h = banner.size
mask = Image.new("L", (w, h), 255)
draw = ImageDraw.Draw(mask)
cut_y = int(h * 0.70)
# Clear the bottom strip only to the right of the chest; chest artwork remains.
draw.rectangle((int(w * 0.29), cut_y, w, h), fill=0)
alpha = banner.getchannel("A")
from PIL import ImageChops
banner.putalpha(ImageChops.multiply(alpha, mask))
bbox = banner.getchannel("A").getbbox()
if bbox:
    banner = banner.crop(bbox)
banner.save(OUT / "daily-reward-clean.png", optimize=True)

# Rebuild the supplied bottle sprite alpha edge without changing the artwork.
# Median cleanup removes isolated cutout specks; a sub-pixel blur smooths stair-step edges.
from PIL import ImageFilter
bottles = Image.open(OUT / "bottles-transparent.png").convert("RGBA")
bottle_alpha = bottles.getchannel("A").filter(ImageFilter.MedianFilter(3)).filter(ImageFilter.GaussianBlur(0.45))
bottle_alpha = bottle_alpha.point(lambda value: 0 if value < 10 else value)
bottles.putalpha(bottle_alpha)
bottle_bbox = bottles.getchannel("A").getbbox()
if bottle_bbox:
    bottles = bottles.crop(bottle_bbox)
bottles.save(OUT / "bottles-transparent.png", optimize=True)
print("bottles-transparent.png", bottles.size, "alpha extrema:", bottles.getchannel("A").getextrema())

for name in ("brand-transparent.png", "daily-reward-clean.png"):
    im = Image.open(OUT / name).convert("RGBA")
    print(name, im.size, "alpha extrema:", im.getchannel("A").getextrema())
