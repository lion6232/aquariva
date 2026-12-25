from pathlib import Path
from PIL import Image
from rembg import remove

ROOT = Path("public/assets/AquaRiva_Premium_Underwater_Assets_v1/reference_sheets")
OUT = Path("public/assets/aquariva-ui")
OUT.mkdir(parents=True, exist_ok=True)
sheet = Image.open(ROOT / "ui_elements_board_05.webp").convert("RGB")

def cut(name, box, pad=0):
    crop = sheet.crop(box)
    result = remove(crop).convert("RGBA")
    # Trim transparent padding; retain a small optical margin.
    alpha = result.getchannel("A")
    bbox = alpha.getbbox()
    if bbox:
        result = result.crop(bbox)
    result.save(OUT / name, "PNG", optimize=True)

# Individually isolate each glass bottle. Crops stop at the glass base,
# excluding the unrelated rock shelf beneath the group.
bottle_boxes = [
    (238, 525, 355, 833),
    (345, 480, 452, 833),
    (435, 440, 590, 835),
    (575, 500, 700, 833),
    (685, 545, 795, 833),
]
bottles = [remove(sheet.crop(box)).convert("RGBA") for box in bottle_boxes]
# Place cutouts on a transparent canvas in the original relative arrangement.
canvas = Image.new("RGBA", (600, 410), (0, 0, 0, 0))
positions = [(8,95),(125,55),(225,10),(370,75),(475,115)]
for im, pos in zip(bottles, positions):
    # uniform downscale to fit the same composition without cropping bottle bases
    im.thumbnail((145, 390), Image.Resampling.LANCZOS)
    canvas.alpha_composite(im, pos)
canvas.save(OUT / "bottles-transparent.png", optimize=True)

# Crop tightly around the authored button and banner, then remove the sheet's
# surrounding underwater scene so only the artwork remains.
cut("play-transparent.png", (145, 875, 775, 1035))
cut("daily-reward-transparent.png", (80, 1045, 970, 1255))
print("Transparent assets generated:")
for p in sorted(OUT.glob("*-transparent.png")):
    im = Image.open(p)
    print(p, im.size, im.getchannel("A").getextrema())

# Trigger workflow after installing its workflow definition.
