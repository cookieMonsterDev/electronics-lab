"""Check that every PCB pad sits on the net circuit_spec.py intends.

Usage: python3 check_pcb_nets.py PADS.json   (PADS.json from easyeda/dump-pads.js)
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from circuit_spec import PARTS  # noqa: E402

pads_by_part = json.loads(Path(sys.argv[1]).read_text())["result"]
problems = []
for designator, (_, _, _, pin_nets) in PARTS.items():
    if designator not in pads_by_part:
        problems.append(f"missing  {designator} is not on the PCB")
        continue
    pad_nets = {pad[0]: pad[3] for pad in pads_by_part[designator]["pads"]}
    for pin, net in pin_nets.items():
        if pad_nets.get(pin) != net:
            problems.append(f"wrong    {designator}-{pin}: PCB net {pad_nets.get(pin)!r}, want {net}")
extra = sorted(set(pads_by_part) - set(PARTS))
if extra:
    problems.append(f"extra    PCB parts not in the spec: {extra}")
print("\n".join(problems) if problems else "OK: every PCB pad is on its intended net")
sys.exit(1 if problems else 0)
