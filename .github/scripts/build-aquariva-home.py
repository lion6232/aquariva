from pathlib import Path
from PIL import Image

root = Path("public/assets/AquaRiva_Premium_Underwater_Assets_v1")
source = Image.open(root / "reference_sheets/home_screen_concept.webp").convert("RGB")
w, h = source.size
out = Path("public/assets/aquariva-ui")
out.mkdir(parents=True, exist_ok=True)

def crop(name, box):
    x1, y1, x2, y2 = box
    source.crop((round(x1*w), round(y1*h), round(x2*w), round(y2*h))).save(out / name, "WEBP", quality=92, method=6)

# Crop only authored elements from the supplied concept sheet; no new artwork.
crop("brand.webp", (0.035, 0.005, 0.56, 0.105))
crop("bottles.webp", (0.075, 0.225, 0.925, 0.585))
crop("play.webp", (0.105, 0.595, 0.895, 0.725))
crop("daily-reward.webp", (0.065, 0.735, 0.935, 0.865))
crop("nav-home.webp", (0.070, 0.900, 0.185, 0.948))
crop("nav-shop.webp", (0.345, 0.900, 0.415, 0.948))
crop("nav-rating.webp", (0.590, 0.900, 0.665, 0.948))
crop("nav-profile.webp", (0.835, 0.900, 0.900, 0.948))
print("Source concept:", source.size)
print("Generated UI crops:", sorted(p.name for p in out.glob("*.webp")))

# Build script revision: trigger the GitHub Actions asset application job.
