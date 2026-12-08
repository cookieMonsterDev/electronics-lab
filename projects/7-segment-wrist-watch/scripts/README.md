# Design scripts

These scripts build the schematic and PCB in EasyEDA Pro from
[`circuit_spec.py`](circuit_spec.py) and check the result. They drive EasyEDA through
the Run API Gateway extension and the bridge server from the
[`easyeda-api-skill`](https://github.com/easyeda/easyeda-api-skill) repository.

## Requirements

- EasyEDA Pro desktop client with the Run API Gateway extension, External Interaction
  enabled, and this project open.
- The bridge running: `node scripts/bridge-server.mjs` in `easyeda-api-skill`
  (listens on `127.0.0.1:49620`).
- Python 3.9+ and `curl`.

The scripts address the project's documents by UUID: schematic `64bbb9724aa37dfc`, its
page `1ae4f5372711f7fa`, and PCB `952018c47f14b15c` ("PCB1 39mm"). If the EasyEDA project
is recreated, update the UUIDs in `generate_schematic.py`, `place_pcb.py` and
`easyeda/*.js`, and the project-library UUIDs of DS1's device in `DEVICE_OVERRIDES` in
`circuit_spec.py` (see [DS1's notched footprint](#ds1s-notched-footprint)); make that
device before step 1.

## Files

| File | Purpose |
| --- | --- |
| `circuit_spec.py` | Every part (LCSC number, schematic position) and the net of each pin |
| `generate_schematic.py` | Writes `build/place-N.js` and `build/wire-N.js` from the spec |
| `check_netlist.py` | Compares an exported netlist with the spec |
| `place_pcb.py` | PCB placement, offline overlap/edge check, writes `build/pcb-place.js` and `build/pcb-extras.js` |
| `check_pcb_nets.py` | Compares the PCB pad nets with the spec |
| `fanout_gnd.py` | Gives every GND pad a via to the inner GND plane, writes `build/fanout-gnd.js` |
| `route_pcb.py` | Runs the autorouter and waits for it |
| `route_missing.py` | Routes the connections the autorouter left open, writes `build/route-missing.js` |
| `place_labels.py` | Places the part designators on the silkscreen, writes `build/pcb-labels.js` |
| `export_fabrication.py` | Saves the Gerber ZIP, pick-and-place and BOM into `../hardware/fabrication/` |
| `export_images.py` | Saves the schematic, the PCB top and bottom layers, and front and back 3D views into `../docs/images/` |
| `export_3d.py` | Saves the STEP model into `../hardware/3d/` and ray-traced renders into `../docs/images/` |
| `run-bridge.sh` | Runs one JavaScript file in EasyEDA and prints the JSON result |
| `easyeda/*.js` | Single EasyEDA steps: clear, export netlist, re-link, import, dump pads, copper and silkscreen, layer stack, design rules, autoroute, copper cleanup, pour and DRC, board marking, fabrication and 3D export |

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

# 4. Layer stack and design rules
./run-bridge.sh easyeda/set-four-layers.js
./run-bridge.sh easyeda/set-fine-rules.js

# 5. Routing (route_pcb.py takes about 8 minutes)
./run-bridge.sh easyeda/clear-routing.js
./run-bridge.sh easyeda/dump-copper.js > build/copper.json
python3 fanout_gnd.py build/copper.json
./run-bridge.sh build/fanout-gnd.js
python3 route_pcb.py
./run-bridge.sh easyeda/dump-copper.js > build/copper.json
python3 route_missing.py build/copper.json
./run-bridge.sh build/route-missing.js
./run-bridge.sh easyeda/remove-dangling-copper.js

# 6. GND pours and DRC
./run-bridge.sh easyeda/pour-and-drc.js

# 7. Silkscreen: designators and the caseback marking
./run-bridge.sh easyeda/dump-silkscreen.js > build/silk.json
python3 place_labels.py build/silk.json
./run-bridge.sh build/pcb-labels.js
./run-bridge.sh easyeda/board-marking.js

# 8. Fabrication files
python3 export_fabrication.py

# 9. Pictures for the docs (open the PCB's 3D preview in EasyEDA first)
python3 export_images.py

# 10. 3D model and ray-traced renders (set each view angle in EasyEDA's 3D view first)
python3 export_3d.py step
python3 export_3d.py render front
```

`easyeda/pour-and-drc.js` pours GND on top, inner 1 and bottom and runs the DRC. Its
expected result is 20 items, all pad-to-peg-hole spacing (see the project README):

- 16 inside the side-button footprints;
- 4 where J1's peg holes meet DS1's pins 1, 2, 9 and 10.

Any other item needs a look. If the DRC flags short tracks the autorouter left, delete
them, then rerun the `dump-copper.js` and `route_missing.py` lines of step 5.

### DS1's notched footprint

DS1 uses a copy of the display device in the project library, `KCSC02-105-PIN1-NOTCH`,
whose pin 1 keeps 0.3 mm from a J1 peg hole at a former J1 position. With J1 where it is
now, the peg holes cut the inner ends of pins 2 and 9 instead, so the notch no longer
helps (see the project README). `circuit_spec.py` points DS1 at it through
`DEVICE_OVERRIDES`, so `generate_schematic.py` places it instead of the LCSC part. The copy
was made by hand in EasyEDA:

1. Save the LCSC footprint and device into the project library under the new names.
2. In the footprint editor, replace pin 1 with two overlapping pads numbered 1 that keep
   0.3 mm from the hole.
3. Point the device copy at the new footprint, keeping the symbol, 3D model and LCSC
   number C698188.
4. Put the project library UUID and the new device UUID into `DEVICE_OVERRIDES`.

A placed part's pads and footprint cannot be changed through the API, so this cannot be
scripted on the board.

## Known EasyEDA behaviour

- A bridge call times out after 30 s, so schematic work is split into chunks of six
  parts.
- Most calls act on the active editor tab, so every script opens its document first.
  Do not switch tabs while the autorouter runs: its status then reads as empty.
- EasyEDA links PCB parts to schematic parts by a UniqueId that a schematic rebuild
  renumbers. Run `easyeda/sync-pcb-ids.js` after every rebuild; without it, imports
  report success but skip new or changed parts.
- The PCB is not paired with the schematic in an EasyEDA board. `easyeda/sync-pcb-ids.js`
  and `easyeda/import-to-pcb.js` therefore pass the schematic's UUID to `importChanges`.
  On an unchanged board that call returned false, so an import through it has not been
  seen to work yet; after a schematic change, check the PCB with `check_pcb_nets.py`.
- Only one autorouter job can run at a time; a new one fails with "engine rejected or
  canvas not ready" until the old job finishes or `pcb_Document.cancelAutoJob` stops it.
- The autorouter uses the rule set's default track width and via. The JLCPCB defaults
  leave no room in front of the MCU's 0.5 mm-pitch pads, so `easyeda/set-fine-rules.js`
  sets 0.127 mm tracks and spacing and 0.45/0.2 mm vias.
- The autorouter's layer list must be in ascending ID order (`[1, 2, 16]`). Given
  `[1, 16, 2]`, it put the tracks for bottom-side pads on inner 2.
- A pour on a PLANE-type layer is created without a net, so inner 1 stays a signal-type
  layer holding a GND pour. EasyEDA refuses the type change while a pour is on the layer.
- Footprint slot regions (button and connector peg holes) are fills on the multi layer.
  The component API does not list them; `easyeda/dump-copper.js` finds them with
  `pcb_Primitive.findPrimitives`. `fanout_gnd.py` and `route_missing.py` keep new copper
  0.6 mm from them, well over the DRC's 0.15 mm.
- Pads of a placed part cannot be edited, and a placed part's footprint cannot be swapped.
  A failed attempt also breaks `getAllPinsByPrimitiveId` until the PCB is closed and
  reopened.
- `lib_Footprint.openInEditor` returned false in this project, and the pad calls that
  followed acted on the open board instead. Edit footprints by hand in the editor.
- Back-silkscreen text must be created with `mirror` false; EasyEDA mirrors it for the
  back side itself. The font has no "·" glyph, so `easyeda/board-marking.js` draws the dot
  as a round fill.
- Exported Gerber, pick-and-place and BOM files have no extension; `export_fabrication.py`
  adds `.zip` and `.csv`. The pick-and-place and BOM files are UTF-16 tab-separated text.
- Ray-traced renders need EasyEDA's 3D view open at the wanted angle; the script cannot
  set the view.
- Bridge scripts run inside the editor page, so they can reach its DOM. The API has no
  3D camera calls, so `easyeda/export-images.js` clicks the 3D preview's own view buttons
  by their titles. That breaks if an EasyEDA update renames them.
- DRC distances come back in units of 10 mil (0.254 mm): a `minDistance` of 0.59 is
  0.15 mm.
- Routing with `existingPrimitiveMode: "keep"` can leave tracks from earlier runs
  connected to nothing; `easyeda/remove-dangling-copper.js` deletes them. It leaves GND
  alone: the GND fanout vias reach the plane only once `easyeda/pour-and-drc.js` pours it.
