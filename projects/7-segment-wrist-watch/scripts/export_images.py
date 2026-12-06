"""Save the schematic, PCB and 3D pictures for the docs into ../docs/images/.

Usage: python3 export_images.py
  Open the PCB's 3D preview in EasyEDA once first; easyeda/export-images.js explains why.
  Writes schematic.png, pcb-top.png, pcb-bottom.png, pcb-3d-front.png and pcb-3d-back.png.
  The bottom-layer view is mirrored so it reads as seen from the back. Needs macOS `sips`
  to crop and mirror.
"""
import base64
import json
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).parent
IMAGE_DIR = HERE.parent / "docs" / "images"
RULER = 20  # the PCB canvas's ruler strip along the top edge (px)
NAMES = {"schematic": "schematic.png", "top": "pcb-top.png", "bottom": "pcb-bottom.png",
         "front": "pcb-3d-front.png", "back": "pcb-3d-back.png"}


def sips(*args):
    return subprocess.run(["sips", *map(str, args)], capture_output=True, text=True, check=True).stdout


def crop_to_board(path, top_margin=0):
    """Crops a picture to a square around the board, which EasyEDA centres in the view."""
    info = sips("-g", "pixelWidth", "-g", "pixelHeight", path).split()
    width, height = int(info[info.index("pixelWidth:") + 1]), int(info[info.index("pixelHeight:") + 1])
    side = min(width, height) - top_margin
    sips("-c", side, side, "--cropOffset", top_margin, (width - side) // 2, path)


def main():
    reply = subprocess.run([str(HERE / "run-bridge.sh"), str(HERE / "easyeda" / "export-images.js")],
                           capture_output=True, text=True, check=True).stdout
    response = json.loads(reply)
    if not response.get("success"):
        sys.exit(response.get("error", reply))
    IMAGE_DIR.mkdir(parents=True, exist_ok=True)
    for key, name in NAMES.items():
        encoded = response["result"].get(key)
        if not encoded:
            print(f"{name}: not exported" + (" (open the 3D preview first)" if key in ("front", "back") else ""))
            continue
        path = IMAGE_DIR / name
        path.write_bytes(base64.b64decode(encoded))
        if key != "schematic":
            crop_to_board(path, RULER if key in ("top", "bottom") else 0)
        if key == "bottom":
            sips("-f", "horizontal", path)
        print(f"{path.relative_to(HERE.parent)} ({path.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
