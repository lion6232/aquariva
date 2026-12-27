from pathlib import Path
from zipfile import ZipFile
import json, shutil

root = Path(__file__).resolve().parents[2]
archive = root / "AquaRiva_Premium_Backgrounds.zip"
target = root / "public/assets/premium-backgrounds"
temp = root / ".premium-backgrounds-extract"
if temp.exists():
    shutil.rmtree(temp)
temp.mkdir(parents=True)
with ZipFile(archive) as z:
    candidates = []
    for info in z.infolist():
        if info.is_dir():
            continue
        suffix = Path(info.filename).suffix.lower()
        if suffix in {".webp", ".png", ".jpg", ".jpeg"}:
            candidates.append(info)
    candidates.sort(key=lambda x: x.filename.lower())
    if len(candidates) != 8:
        raise SystemExit(f"Expected exactly 8 background images, found {len(candidates)}: {[x.filename for x in candidates]}")
    if target.exists():
        shutil.rmtree(target)
    target.mkdir(parents=True)
    catalog = []
    for number, info in enumerate(candidates, 1):
        suffix = Path(info.filename).suffix.lower()
        name = Path(info.filename).stem.replace("-", " ").replace("_", " ").strip().title()
        filename = f"background_{number:02d}{suffix}"
        out = target / filename
        out.write_bytes(z.read(info))
        catalog.append({
            "id": f"background_{number:02d}",
            "name": name or f"Background {number}",
            "src": f"/assets/premium-backgrounds/{filename}",
            "source_name": info.filename
        })
    (target / "catalog.json").write_text(json.dumps(catalog, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
shutil.rmtree(temp, ignore_errors=True)
print("Installed 8 premium backgrounds:")
for item in catalog:
    print(f"{item['id']} | {item['name']} | {item['source_name']} | {item['src']}")
