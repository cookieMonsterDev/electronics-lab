"""PCB placement for the 42 mm round watch, with an offline overlap and edge check.

Coordinates are mm from the board centre, +Y towards 12 o'clock.
Usage: python3 place_pcb.py PADS.json
  PADS.json is the output of easyeda/dump-pads.js. Prints placement problems and writes
  build/pcb-place.js (moves the parts) and build/pcb-extras.js (outline, screw and strap
  holes, highlighting silkscreen).
"""
import json
import math
import sys
from pathlib import Path

MIL = 1 / 0.0254  # mil per mm
BOARD_R = 21.0  # 42 mm board
EDGE_KEEP = 0.8  # min copper/body distance from the edge (mm)
GAP = 0.25  # min body-to-body gap (mm)

# designator: (x, y, rotation, side)
BTN_R, BTN_ANGLE = BOARD_R - 2.15, 28  # side buttons at the edge, just outside the diagonal screws
USB_X = -(BOARD_R - 4.25)  # USB-C at 9 o'clock on the back, between the left buttons


def button(theta):
    """Button centred on the edge ring, actuator facing radially outward."""
    a = math.radians(theta)
    return (round(BTN_R * math.cos(a), 3), round(BTN_R * math.sin(a), 3), (theta + 90) % 360, "T")


P = {
    # --- front: display row and colon ---
    "DS1": (-12.15, 1.0, 0, "T"), "DS2": (-4.6, 1.0, 0, "T"),
    "DS3": (4.6, 1.0, 0, "T"), "DS4": (12.15, 1.0, 0, "T"),
    "D2": (0, 3.2, 90, "T"), "D3": (0, -1.2, 90, "T"),
    # --- front: highlight LED wire pads inside the right end of the highlighting zone (+ on top) ---
    "J3": (7.6, 11.6, 270, "T"),
    # --- front: segment resistors between digits and MCU ---
    "R11": (-7.8, -6.2, 90, "T"), "R12": (-5.2, -6.2, 90, "T"), "R13": (-2.6, -6.2, 90, "T"),
    "R14": (0.0, -6.2, 90, "T"), "R15": (2.6, -6.2, 90, "T"), "R16": (5.2, -6.2, 90, "T"),
    "R17": (7.8, -6.2, 90, "T"),
    # --- front: MCU (7 x 7 mm UFQFPN48) and support ---
    "U1": (0, -11.5, 0, "T"),
    "C5": (5.0, -9.4, 90, "T"), "C6": (5.0, -11.6, 90, "T"), "C13": (5.0, -13.8, 90, "T"),
    "C7": (-5.0, -13.4, 90, "T"), "C8": (-6.4, -13.4, 90, "T"),
    "X1": (-5.3, -9.6, 90, "T"), "C10": (-7.5, -8.8, 0, "T"), "C11": (-7.5, -10.4, 0, "T"),
    "C9": (-2.0, -16.4, 0, "T"), "R10": (2.0, -16.4, 0, "T"),
    "R4": (6.5, -10.5, 90, "T"),
    "R7": (6.5, -12.8, 90, "T"), "R8": (7.9, -12.8, 90, "T"),
    # --- front: 4 side buttons, a pair on each side ---
    "SW1": button(180 - BTN_ANGLE), "SW2": button(180 + BTN_ANGLE),
    "SW4": button(BTN_ANGLE), "SW5": button(-BTN_ANGLE),
    # --- back: USB-C at 9 o'clock, ESD and CC resistors ---
    "J1": (USB_X, 0.0, 90, "B"),
    "U4": (USB_X + 5.8, 0.0, 90, "B"),
    "R1": (USB_X + 5.7, 2.6, 0, "B"), "R2": (USB_X + 5.7, -2.6, 0, "B"),
    # --- back: charger, power path, LDO, battery sense ---
    "C1": (5.4, -11.0, 90, "B"), "D1": (7.4, -14.5, 90, "B"),
    "U2": (5.4, -6.8, 0, "B"), "R3": (7.6, -6.8, 90, "B"), "C2": (5.4, -3.6, 0, "B"),
    "Q3": (9.8, -6.4, 0, "B"),
    "U3": (0.0, -14.5, 0, "B"), "C3": (-3.0, -14.5, 90, "B"), "C4": (3.0, -14.5, 90, "B"),
    "R5": (-1.2, -6.4, 90, "B"), "R6": (0.1, -6.4, 90, "B"), "C12": (1.4, -6.4, 90, "B"),
    # --- back: battery connector and reset button ---
    "J2": (13.0, -1.0, 0, "B"),
    "SW3": (-4.6, -6.2, 0, "B"),
    # --- back: digit drivers, colon resistors, highlight driver (front kept clear for the tube) ---
    "Q1": (-6.0, 5.4, 0, "B"), "Q2": (4.0, 5.4, 0, "B"),
    "R18": (-1.2, 6.0, 90, "B"), "R19": (1.2, 6.0, 90, "B"),
    "R20": (8.6, 6.2, 0, "B"), "Q4": (2.6, 11.0, 0, "B"), "R21": (-0.2, 11.0, 90, "B"),
}

# Highlighting zone on the front: light bar along X, held by 4 strap/pin holes (non-plated).
TUBE_Y, TUBE_HALF_LEN, TUBE_HALF_W = 11.6, 9.0, 2.6
TUBE_HOLE_X, TUBE_HOLE_DY, TUBE_HOLE_D = 5.0, 3.5, 1.1
TUBE_HOLES = [(sx * TUBE_HOLE_X, TUBE_Y + sy * TUBE_HOLE_DY) for sx in (-1, 1) for sy in (-1, 1)]
# Case screws on the diagonals near the edge, like the reference watch: M1.6 on GND-plated rings.
SCREW_R, SCREW_HOLE_D, SCREW_PAD_D = 17.5, 1.7, 3.2
SCREWS = [(round(sx * SCREW_R / 2 ** 0.5, 3), round(sy * SCREW_R / 2 ** 0.5, 3)) for sx in (-1, 1) for sy in (-1, 1)]

# Keep-outs that block a side: (x, y, half_w, half_h, side) in mm.
TH_KEEPOUT = [(P["J3"][0], P["J3"][1] + dy, 0.9, 0.9, "B") for dy in (-1.27, 1.27)]
# The zone stays clear of other front parts (its right end holds the J3 pads).
TH_KEEPOUT += [(-1.5, TUBE_Y, TUBE_HALF_LEN - 1.5, TUBE_HALF_W, "T")]
TH_KEEPOUT += [(x, y, TUBE_HOLE_D / 2 + 0.2, TUBE_HOLE_D / 2 + 0.2, s) for x, y in TUBE_HOLES for s in "TB"]
TH_KEEPOUT += [(x, y, SCREW_PAD_D / 2 + 0.15, SCREW_PAD_D / 2 + 0.15, s) for x, y in SCREWS for s in "TB"]

# Real body half-sizes (mm) where pads alone understate the part.
BODY = {
    "DS": (3.45, 5.0), "J1": (5.75, 3.68), "J2": (2.0, 2.1), "X1": (1.6, 0.75), "SW3": (2.0, 1.5),
    "SW1": (2.25, 1.75), "SW2": (2.25, 1.75), "SW4": (2.25, 1.75), "SW5": (2.25, 1.75),
    "J3": (2.55, 1.27),
}
EDGE_EXEMPT = {"J1", "SW1", "SW2", "SW4", "SW5"}  # meant to sit on the edge


def half_size(des, info):
    for key, size in BODY.items():
        if des == key or (key == "DS" and des.startswith("DS")):
            return size
    pads = info["pads"]
    xs = [abs(p[1]) for p in pads] or [0]
    ys = [abs(p[2]) for p in pads] or [0]
    hw, hh = max(xs) / MIL + 0.45, max(ys) / MIL + 0.45
    # pads.json reports pads at the part's current rotation; return the 0-degree frame.
    return (hh, hw) if round(info["rot"]) % 180 == 90 else (hw, hh)


def corners(b):
    x, y, hw, hh, rot = b
    c, s = math.cos(math.radians(rot)), math.sin(math.radians(rot))
    return [(x + dx * c - dy * s, y + dx * s + dy * c) for dx, dy in ((-hw, -hh), (hw, -hh), (hw, hh), (-hw, hh))]


def overlap(a, b, gap):
    """Separating-axis test for two rotated rectangles grown by gap/2 each."""
    a = (a[0], a[1], a[2] + gap / 2, a[3] + gap / 2, a[4])
    b = (b[0], b[1], b[2] + gap / 2, b[3] + gap / 2, b[4])
    ca, cb = corners(a), corners(b)
    for rot in (a[4], a[4] + 90, b[4], b[4] + 90):
        ax = (math.cos(math.radians(rot)), math.sin(math.radians(rot)))
        pa = [px * ax[0] + py * ax[1] for px, py in ca]
        pb = [px * ax[0] + py * ax[1] for px, py in cb]
        if max(pa) <= min(pb) or max(pb) <= min(pa):
            return False
    return True


def main():
    with open(sys.argv[1]) as f:
        pads = json.load(f)["result"]
    problems = []
    missing = sorted(set(pads) - set(P))
    if missing:
        problems.append(f"unplaced: {missing}")
    boxes = {d: (x, y, *half_size(d, pads[d]), r) for d, (x, y, r, _) in P.items()}
    sides = {d: P[d][3] for d in P}
    for d, b in boxes.items():
        far = max(math.hypot(cx, cy) for cx, cy in corners(b))
        if d not in EDGE_EXEMPT and far > BOARD_R - EDGE_KEEP:
            problems.append(f"edge     {d}: corner at r={far:.2f} mm")
    for i, (x, y, w, h, side) in enumerate(TH_KEEPOUT):
        boxes[f"KO{i}"] = (x, y, w, h, 0)
        sides[f"KO{i}"] = side
    names = list(boxes)
    for i, a in enumerate(names):
        for b in names[i + 1:]:
            if sides[a] == sides[b] and not (a.startswith("KO") and b.startswith("KO")) and overlap(boxes[a], boxes[b], GAP):
                problems.append(f"overlap  {a} / {b}")
    print("\n".join(problems) if problems else "OK: no overlaps, all parts inside the edge keep-out")

    rows = [[d, round(x * MIL, 2), round(y * MIL, 2), r, s] for d, (x, y, r, s) in P.items()]
    js = """const EPCB_LayerId = { TOP: 1, BOTTOM: 2, TOP_SILKSCREEN: 3, BOTTOM_SILKSCREEN: 4, BOARD_OUTLINE: 11, MULTI: 12 };
const rows = %s;
const all = await eda.pcb_PrimitiveComponent.getAll();
const out = [];
for (const [des, x, y, rot, side] of rows) {
  const c = all.find(v => v.getState_Designator() === des);
  if (!c) { out.push(des + ": not found"); continue; }
  const layer = side === "T" ? EPCB_LayerId.TOP : EPCB_LayerId.BOTTOM;
  const m = await eda.pcb_PrimitiveComponent.modify(c.getState_PrimitiveId(), { layer, x, y, rotation: rot });
  if (!m) out.push(des + ": modify failed");
}
return { moved: rows.length - out.length, problems: out };
""" % json.dumps(rows)
    build = Path(__file__).parent / "build"
    build.mkdir(exist_ok=True)
    (build / "pcb-place.js").write_text(OPEN_PCB + js)

    m = lambda v: round(v * MIL, 2)  # noqa: E731
    jx, jy = P["J3"][0], P["J3"][1]
    extras = {
        "outline_r": m(BOARD_R),
        "screws": [[m(x), m(y)] for x, y in SCREWS], "screw_pad": m(SCREW_PAD_D), "screw_hole": m(SCREW_HOLE_D),
        "tube_holes": [[m(x), m(y)] for x, y in TUBE_HOLES], "tube_hole": m(TUBE_HOLE_D),
        # tube zone outline on the front silkscreen, between the strap holes
        "tube_box": [m(-TUBE_HALF_LEN), m(TUBE_Y - TUBE_HALF_W), m(TUBE_HALF_LEN), m(TUBE_Y + TUBE_HALF_W)],
        "labels": [["+", m(jx - 1.6), m(jy + 1.27)], ["-", m(jx - 1.6), m(jy - 1.27)], ["HIGHLIGHTING", m(-1.8), m(TUBE_Y)]],
    }
    (build / "pcb-extras.js").write_text(OPEN_PCB + EXTRAS % json.dumps(extras))


# PCB document of the EasyEDA project; scripts re-open it because the editor may show another tab.
PCB_UUID = "b8e26d52d00310a6"
OPEN_PCB = """await eda.dmt_EditorControl.openDocument("%s");
await new Promise(r => setTimeout(r, 1500));
""" % PCB_UUID

EXTRAS = """const E = %s;
// Remove what an earlier run created: the hole pads (H*, T*), front-silk lines and strings,
// old outline. Only those pads: freshly imported parts also list their pads as free pads.
const oldPads = (await eda.pcb_PrimitivePad.getAll()).filter(p => /^[HT]\\d+$/.test(p.getState_PadNumber()));
if (oldPads.length) await eda.pcb_PrimitivePad.delete(oldPads.map(p => p.getState_PrimitiveId()));
const oldLines = await eda.pcb_PrimitivePolyline.getAll(undefined, 3);
if (oldLines.length) await eda.pcb_PrimitivePolyline.delete(oldLines.map(p => p.getState_PrimitiveId()));
const oldStr = await eda.pcb_PrimitiveString.getAll(3);
if (oldStr.length) await eda.pcb_PrimitiveString.delete(oldStr.map(p => p.getState_PrimitiveId()));
const oldOut = await eda.pcb_PrimitivePolyline.getAll(undefined, 11);
if (oldOut.length) await eda.pcb_PrimitivePolyline.delete(oldOut.map(p => p.getState_PrimitiveId()));
const res = { removed: [oldPads.length, oldLines.length, oldStr.length, oldOut.length], made: [] };
const poly = eda.pcb_MathPolygon.createPolygon(["CIRCLE", 0, 0, E.outline_r]);
res.made.push("outline:" + !!(await eda.pcb_PrimitivePolyline.create("", 11, poly, 6)));
let n = 0;
for (const [x, y] of E.screws) {
  const p = await eda.pcb_PrimitivePad.create(12, "H" + (++n), x, y, 0, ["ELLIPSE", E.screw_pad, E.screw_pad], "GND", ["ROUND", E.screw_hole], 0, 0, 0, true);
  res.made.push("screw:" + !!p);
}
for (const [x, y] of E.tube_holes) {
  const p = await eda.pcb_PrimitivePad.create(12, "T" + (++n), x, y, 0, ["ELLIPSE", E.tube_hole, E.tube_hole], "", ["ROUND", E.tube_hole], 0, 0, 0, false);
  res.made.push("tube:" + !!p);
}
const [x0, y0, x1, y1] = E.tube_box;
try {
  const box = eda.pcb_MathPolygon.createPolygon([x0, y0, "L", x1, y0, x1, y1, x0, y1, x0, y0]);
  res.made.push("silk:" + !!(await eda.pcb_PrimitivePolyline.create("", 3, box, 6)));
} catch (e) { res.made.push("silk: " + e.message); }
for (const [t, x, y] of E.labels) {
  try {
    const s = await eda.pcb_PrimitiveString.create(3, x, y, t, "default", t.length > 1 ? 30 : 40, 5, "CENTER", 0, false, 0, false, false);
    res.made.push("text " + t + ":" + !!s);
  } catch (e) { res.made.push("text " + t + ": " + e.message); }
}
await eda.pcb_Document.zoomToBoardOutline();
return res;
"""

if __name__ == "__main__":
    main()
