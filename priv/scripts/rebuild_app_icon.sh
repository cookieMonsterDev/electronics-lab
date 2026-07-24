#!/usr/bin/env bash
# Regenerate priv/icon.png and macos/Equuleus.app's AppIcon.icns from priv/icon.svg.
# Requires: npx (Node), sips, iconutil (macOS).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

SVG="${1:-priv/icon.svg}"
PNG="priv/icon.png"
ICONSET="macos/AppIcon.iconset"
ICNS="macos/Equuleus.app/Contents/Resources/AppIcon.icns"

# Rasterize SVG → PNG (resvg CLI), then build a macOS .icns for the Dock.
npx --yes @resvg/resvg-js-cli "$SVG" "$PNG"

# Optional Windows .ico (Pillow). Skip quietly if Pillow isn't installed.
if python3 -c "from PIL import Image" 2>/dev/null; then
  python3 - <<'PY'
from pathlib import Path
from PIL import Image
src = Path("priv/icon.png")
out = Path("priv/icon.ico")
sizes = [16, 32, 48, 64, 128, 256]
img = Image.open(src).convert("RGBA")
largest = img.resize((256, 256), Image.Resampling.LANCZOS)
others = [img.resize((s, s), Image.Resampling.LANCZOS) for s in sizes[:-1]]
largest.save(out, format="ICO", sizes=[(s, s) for s in sizes], append_images=others)
print("wrote", out)
PY
fi

rm -rf "$ICONSET"
mkdir -p "$ICONSET" "$(dirname "$ICNS")"

export ROOT PNG ICONSET
python3 - <<'PY'
from pathlib import Path
import subprocess
import os

root = Path(os.environ["ROOT"])
src = root / os.environ["PNG"]
iconset = root / os.environ["ICONSET"]
entries = [
    (16, False),
    (32, True),   # 16@2x
    (32, False),
    (64, True),   # 32@2x
    (128, False),
    (256, True),  # 128@2x
    (256, False),
    (512, True),  # 256@2x
    (512, False),
    (1024, True), # 512@2x
]
for i, (px, retina) in enumerate(entries):
    base = px // 2 if retina else px
    name = f"icon_{base}x{base}@2x.png" if retina else f"icon_{base}x{base}.png"
    tmp = root / "macos" / f"_gen_{i}.png"
    subprocess.check_call(
        ["sips", "-z", str(px), str(px), str(src), "--out", str(tmp)],
        stdout=subprocess.DEVNULL,
    )
    tmp.replace(iconset / name)
    print(name, px)
PY

iconutil -c icns "$ICONSET" -o "$ICNS"
rm -rf "$ICONSET"
find macos -maxdepth 1 -name '_gen_*.png' -delete
touch macos/Equuleus.app
echo "Wrote $PNG and $ICNS"
