"""Export the Gerber ZIP, pick-and-place and BOM from EasyEDA into hardware/fabrication/.

Usage: python3 export_fabrication.py
"""
import base64
import json
import subprocess
from pathlib import Path

HERE = Path(__file__).parent
OUTPUT_DIR = HERE.parent / "hardware" / "fabrication"
# EasyEDA names the exported Gerber ZIP, pick-and-place and BOM files without an extension.
EXTENSIONS = {"gerber": ".zip", "pickAndPlace": ".csv", "bom": ".csv"}


def main():
    reply = subprocess.run([str(HERE / "run-bridge.sh"), str(HERE / "easyeda" / "export-fabrication.js")],
                           capture_output=True, text=True, check=True).stdout
    response = json.loads(reply)
    if not response.get("success"):
        raise RuntimeError(response.get("error", reply))
    OUTPUT_DIR.mkdir(parents=True, exist_ok=True)
    for kind, exported in response["result"].items():
        if not exported:
            print(f"{kind}: EasyEDA returned no file")
            continue
        name = exported["name"]
        if not name.endswith(EXTENSIONS[kind]):
            name += EXTENSIONS[kind]
        target = OUTPUT_DIR / name
        target.write_bytes(base64.b64decode(exported["base64"]))
        print(f"{kind}: {target.relative_to(HERE.parent)} ({target.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
