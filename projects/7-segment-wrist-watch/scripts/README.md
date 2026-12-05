# Design scripts

These scripts build the schematic and PCB in EasyEDA Pro from
[`circuit_spec.py`](circuit_spec.py) and check the result. They drive EasyEDA through
the Run API Gateway extension and the bridge server from the `easyeda-api-skill`
repository.

## Requirements

- EasyEDA Pro desktop client with the Run API Gateway extension, External Interaction
  enabled, and this project open.
- The bridge running: `node scripts/bridge-server.mjs` in `easyeda-api-skill`
  (listens on `127.0.0.1:49620`).
- Python 3.9+ and `curl`.

The scripts address the project's documents by UUID: schematic page `1ae4f5372711f7fa`
and PCB `b8e26d52d00310a6`. If the EasyEDA project is recreated, update the UUIDs in
`generate_schematic.py`, `place_pcb.py` and `easyeda/*.js`.

## Files

| File | Purpose |
| --- | --- |
| `circuit_spec.py` | Every part (LCSC number, schematic position) and the net of each pin |
| `generate_schematic.py` | Writes `build/place-N.js` and `build/wire-N.js` from the spec |
| `check_netlist.py` | Compares an exported netlist with the spec |
| `place_pcb.py` | PCB placement, offline overlap/edge check, writes `build/pcb-place.js` and `build/pcb-extras.js` |
| `check_pcb_nets.py` | Compares the PCB pad nets with the spec |
| `route_pcb.py` | Runs the autorouter and waits for it |
| `export_fabrication.py` | Saves the Gerber ZIP, pick-and-place and BOM into `../hardware/fabrication/` |
| `export_3d.py` | Saves the STEP model into `../hardware/3d/` and ray-traced renders into `../docs/images/` |
| `run-bridge.sh` | Runs one JavaScript file in EasyEDA and prints the JSON result |
| `easyeda/*.js` | Single EasyEDA steps: clear, export netlist, re-link, import, dump pads, track width, autoroute, copper cleanup, pour and DRC, fabrication and 3D export |

`build/` holds generated files and is not committed.

## Rebuilding the design

Run from this directory. Each step prints its result; stop if a check fails.

```sh
# 1. Schematic
python3 generate_schematic.py
./run-bridge.sh easyeda/clear-schematic.js
for f in $(ls build/place-*.js | sort -t- -k2 -n); do ./run-bridge.sh "$f"; done
for f in $(ls build/wire-*.js | sort -t- -k2 -n); do ./run-bridge.sh "$f"; done
./run-bridge.sh easyeda/export-netlist.js \
  | python3 -c 'import json,sys; open("build/netlist.net","w").write(json.load(sys.stdin)["result"]["netlist"])'
python3 check_netlist.py build/netlist.net

# 2. PCB parts and nets
./run-bridge.sh easyeda/sync-pcb-ids.js
./run-bridge.sh easyeda/dump-pads.js > build/pads.json
python3 check_pcb_nets.py build/pads.json

# 3. Placement, outline, holes and silkscreen
python3 place_pcb.py build/pads.json
./run-bridge.sh build/pcb-place.js
./run-bridge.sh build/pcb-extras.js

# 4. Routing and DRC
./run-bridge.sh easyeda/set-track-width.js
python3 route_pcb.py
./run-bridge.sh easyeda/remove-dangling-copper.js

# 5. Fabrication files
python3 export_fabrication.py

# 6. 3D model and renders (set each view angle in EasyEDA's 3D view first)
python3 export_3d.py step
python3 export_3d.py render front
```

`easyeda/pour-and-drc.js` adds GND pours on both layers and runs the DRC. It is not part
of the current build: the pours it created overlapped pads of other nets, so GND is
routed as tracks for now.

## Known EasyEDA behaviour

- A bridge call times out after 30 s, so schematic work is split into chunks of six
  parts.
- Most calls act on the active editor tab, so every script opens its document first.
  Do not switch tabs while the autorouter runs: its status then reads as empty.
- EasyEDA links PCB parts to schematic parts by a UniqueId that a schematic rebuild
  renumbers. Run `easyeda/sync-pcb-ids.js` after every rebuild; without it, imports
  report success but skip new or changed parts.
- Only one autorouter job can run at a time; a new one fails with "engine rejected or
  canvas not ready" until the old job finishes or `pcb_Document.cancelAutoJob` stops it.
- The autorouter uses the rule set's default track width. The JLCPCB default of
  0.254 mm leaves no room between the MCU's 0.5 mm-pitch pads, so
  `easyeda/set-track-width.js` lowers it to 0.152 mm.
- Routing with `existingPrimitiveMode: "keep"` can leave tracks from earlier runs
  connected to nothing; `easyeda/remove-dangling-copper.js` deletes them.
