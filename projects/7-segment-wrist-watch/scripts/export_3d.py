"""Export the 3D model and ray-traced renders of the board from EasyEDA.

Usage:
  python3 export_3d.py step         writes ../hardware/3d/7-segment-wrist-watch.step
  python3 export_3d.py render NAME  writes ../docs/images/NAME.png from the current 3D view

The EasyEDA API cannot move the 3D camera, so set the view angle by hand before each render.
"""
import base64
import json
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).parent
STEP_DIR = HERE.parent / "hardware" / "3d"
IMAGE_DIR = HERE.parent / "docs" / "images"


def run_js_file(name):
    reply = subprocess.run([str(HERE / "run-bridge.sh"), str(HERE / "easyeda" / name)],
                           capture_output=True, text=True, check=True).stdout
    response = json.loads(reply)
    if not response.get("success"):
        raise RuntimeError(response.get("error", reply))
    return response["result"]


def save(target, encoded):
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(base64.b64decode(encoded))
    print(f"{target.relative_to(HERE.parent)} ({target.stat().st_size} bytes)")


def main():
    if sys.argv[1:] == ["step"]:
        exported = run_js_file("export-step.js")
        if not exported:
            sys.exit("EasyEDA returned no STEP file")
        save(STEP_DIR / "7-segment-wrist-watch.step", exported["base64"])
    elif len(sys.argv) == 3 and sys.argv[1] == "render":
        exported = run_js_file("export-render.js")
        if not exported["png"]:
            sys.exit("No ray-traced frame: open the 3D view with ray tracing on, then retry")
        save(IMAGE_DIR / f"{sys.argv[2]}.png", exported["png"])
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
