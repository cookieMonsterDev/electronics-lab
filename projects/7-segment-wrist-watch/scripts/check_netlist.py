"""Compare a Protel2 netlist exported by EasyEDA with circuit_spec.py.

Usage: python3 check_netlist.py NETLIST.net

Reports pins whose net differs, pins missing from the netlist, and nets
that EasyEDA merged together (two spec nets sharing one netlist net).
"""
import re
import sys
from collections import defaultdict
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from circuit_spec import PARTS  # noqa: E402

text = Path(sys.argv[1]).read_text()

# Net blocks look like: ( NETNAME  DES-PIN  DES-PIN ... )
actual = {}
nets = {}
for block in re.findall(r"\(\s*\n(.*?)\n\s*\)", text, re.S):
    lines = [ln.strip() for ln in block.splitlines() if ln.strip()]
    if not lines:
        continue
    name, members = lines[0], [ln.split()[0] for ln in lines[1:]]
    nets[name] = members
    for m in members:
        actual[m] = name

expected = {}
for des, (_, _, _, pins) in PARTS.items():
    for pin, net in pins.items():
        expected[f"{des}-{pin}"] = net

problems = []
for node, net in sorted(expected.items()):
    got = actual.get(node)
    if got is None:
        problems.append(f"missing  {node} (want {net})")
    elif got != net:
        problems.append(f"wrong    {node}: got {got}, want {net}")

spec_to_actual = defaultdict(set)
for node, net in expected.items():
    if node in actual:
        spec_to_actual[actual[node]].add(net)
for got, wanted in spec_to_actual.items():
    if len(wanted) > 1:
        problems.append(f"merged   netlist net {got} joins {sorted(wanted)}")

extra = [n for n in actual if n not in expected]
print(f"netlist nets: {len(nets)}, connected pins: {len(actual)}, spec pins: {len(expected)}")
print("extra connected pins not in spec:", extra or "none")
print("\n".join(problems) if problems else "OK: every spec pin is on its intended net")
