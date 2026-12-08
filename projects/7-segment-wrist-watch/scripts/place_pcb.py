"""PCB placement for the 39 mm round watch, with an offline overlap and edge check.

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
BOARD_R = 19.5  # 39 mm board
EDGE_KEEP = 0.8  # min copper/body distance from the edge (mm)
GAP = 0.25  # min body-to-body gap (mm)
PAD_MARGIN = 0.45  # pad centre to body edge where the body size is unknown (mm)
PAD_MARGIN_KNOWN_BODY = 0.2  # pad centre to pad edge, for parts with a known body (mm)

# designator: (x, y, rotation, side)
# Side buttons at the edge, between the diagonal screws and the outer digits. They clear both
# only between 28.14 and 28.38 degrees, so the angle sits in the middle of that range.
BTN_R, BTN_ANGLE = BOARD_R - 2.15, 28.25
USB_X = -(BOARD_R - 4.25)  # USB-C at 9 o'clock on the back, between the left buttons


def button(theta):
    """Button centred on the edge ring, actuator facing radially outward."""
    a = math.radians(theta)
    return (round(BTN_R * math.cos(a), 3), round(BTN_R * math.sin(a), 3), (theta + 90) % 360, "T")


P = {
    # --- front: display row and colon ---
    "DS1": (-12.15, 0.0, 0, "T"), "DS2": (-4.6, 0.0, 0, "T"),
    "DS3": (4.6, 0.0, 0, "T"), "DS4": (12.15, 0.0, 0, "T"),
    "D2": (0, 2.2, 90, "T"), "D3": (0, -2.2, 90, "T"),
    # --- front: LED pads inside both ends of the highlighting zone (+ on top) ---
    "J3": (7.6, 11.6, 270, "T"), "J4": (-7.6, 11.6, 270, "T"),
    # --- front: segment resistors between digits and MCU, in the order of the MCU pins
    # below them (MCU_G..MCU_D on the top row, MCU_C..MCU_A round the top-right corner) ---
    "R17": (-2.4, -6.2, 90, "T"), "R16": (-0.8, -6.2, 90, "T"), "R15": (0.8, -6.2, 90, "T"),
    "R14": (2.4, -6.2, 90, "T"), "R13": (4.0, -6.2, 90, "T"), "R12": (5.6, -6.2, 90, "T"),
    "R11": (7.2, -6.2, 90, "T"),
    # --- front: MCU (7 x 7 mm UFQFPN48), turned so segment pins face the resistors, USB faces
    # J1 and the crystal pins face right; decoupling next to each supply pin pair. The 2 mm
    # gap below the resistor row leaves room to fan the top-row pins out ---
    "U1": (0, -12.5, 90, "T"),
    "C5": (-5.1, -8.0, 0, "T"), "C6": (4.75, -11.1, 90, "T"), "C13": (4.4, -17.1, 0, "T"),
    "C7": (-5.0, -15.0, 90, "T"), "C8": (-6.2, -15.0, 90, "T"),
    "X1": (6.3, -13.6, 90, "T"), "C10": (7.95, -12.9, 90, "T"), "C11": (7.95, -14.9, 90, "T"),
    # BTN1's pull-down sits below pins 45 and 46, keeping the band between the bottom pins and
    # the board edge free for the digit lines (pins 40 to 43) to escape.
    "R10": (2.2, -17.3, 0, "T"),
    "R4": (-5.3, -11.2, 90, "T"),
    "R7": (-6.6, -11.2, 90, "T"), "R8": (-7.9, -11.2, 90, "T"),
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
    # NRST capacitor beside the reset button, which keeps the crystal side of the MCU clear
    "C9": (-8.0, -6.2, 90, "B"),
    # --- back: digit drivers, colon resistors, highlight driver (front kept clear for the HIGHLIGHTING zone) ---
    "Q1": (-6.0, 5.4, 0, "B"), "Q2": (4.0, 5.4, 0, "B"),
    "R18": (-1.2, 6.0, 90, "B"), "R19": (1.2, 6.0, 90, "B"),
    "R20": (8.6, 6.2, 0, "B"), "R22": (-8.6, 6.2, 0, "B"), "Q4": (2.6, 11.0, 0, "B"), "R21": (-0.2, 11.0, 90, "B"),
    "Q5": (-2.9, 11.0, 0, "B"), "R23": (-2.9, 13.4, 0, "B"),
}

# Highlighting zone on the front: light bar along X, held by 4 strap/pin holes (non-plated).
HIGHLIGHT_Y, HIGHLIGHT_HALF_LEN, HIGHLIGHT_HALF_W = 11.6, 9.0, 2.6
HIGHLIGHT_HOLE_X, HIGHLIGHT_HOLE_DY, HIGHLIGHT_HOLE_D = 5.0, 3.5, 1.1
HIGHLIGHT_HOLES = [(sx * HIGHLIGHT_HOLE_X, HIGHLIGHT_Y + sy * HIGHLIGHT_HOLE_DY) for sx in (-1, 1) for sy in (-1, 1)]
# Case screws on the diagonals near the edge, like the reference watch: M1.6 on GND-plated rings.
SCREW_R, SCREW_HOLE_D, SCREW_PAD_D = 17.2, 1.7, 3.2
SCREWS = [(round(sx * SCREW_R / 2 ** 0.5, 3), round(sy * SCREW_R / 2 ** 0.5, 3)) for sx in (-1, 1) for sy in (-1, 1)]

# Keep-outs that block a side: (x, y, half_w, half_h, side) in mm.
TH_KEEPOUT = [(P[j][0], P[j][1] + dy, 0.9, 0.9, "B") for j in ("J3", "J4") for dy in (-1.27, 1.27)]
# The zone stays clear of other front parts (its ends hold the J3 and J4 pads).
TH_KEEPOUT += [(0, HIGHLIGHT_Y, HIGHLIGHT_HALF_LEN - 3.0, HIGHLIGHT_HALF_W, "T")]
TH_KEEPOUT += [(x, y, HIGHLIGHT_HOLE_D / 2 + 0.2, HIGHLIGHT_HOLE_D / 2 + 0.2, s) for x, y in HIGHLIGHT_HOLES for s in "TB"]
TH_KEEPOUT += [(x, y, SCREW_PAD_D / 2 + 0.15, SCREW_PAD_D / 2 + 0.15, s) for x, y in SCREWS for s in "TB"]

# Real body half-sizes (mm) where pads alone understate the part.
BODY = {
    "DS": (3.45, 5.0), "J1": (5.75, 3.68), "J2": (2.0, 2.1), "X1": (1.6, 0.75), "SW3": (2.0, 1.5),
    "SW1": (2.25, 1.75), "SW2": (2.25, 1.75), "SW4": (2.25, 1.75), "SW5": (2.25, 1.75),
    "J3": (2.55, 1.27), "J4": (2.55, 1.27),
}
EDGE_EXEMPT = {"J1", "SW1", "SW2", "SW4", "SW5"}  # meant to sit on the edge


def half_size(des, info):
    """Half width and height in the part's 0-degree frame: the pad centres plus a margin
    for the pad itself, or the real body where known (but never less than the pads)."""
    pads = info["pads"]
    xs = [abs(p[1]) / MIL for p in pads] or [0]
    ys = [abs(p[2]) / MIL for p in pads] or [0]
    # pads.json reports pads at the part's current rotation; turn back to the 0-degree frame.
    if round(info["rot"]) % 180 == 90:
        xs, ys = ys, xs
    for key, (bw, bh) in BODY.items():
        if des == key or (key == "DS" and des.startswith("DS")):
            if round(info["rot"]) % 90:
                return bw, bh  # pads of a part at an odd angle do not map onto its frame
            return max(bw, max(xs) + PAD_MARGIN_KNOWN_BODY), max(bh, max(ys) + PAD_MARGIN_KNOWN_BODY)
    return max(xs) + PAD_MARGIN, max(ys) + PAD_MARGIN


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
    jx, jy = P["J3"][0], P["J3"][1]  # J4 mirrors J3 across the vertical axis
    extras = {
        "outline_r": m(BOARD_R),
        "screws": [[m(x), m(y)] for x, y in SCREWS], "screw_pad": m(SCREW_PAD_D), "screw_hole": m(SCREW_HOLE_D),
        "highlight_holes": [[m(x), m(y)] for x, y in HIGHLIGHT_HOLES], "highlight_hole": m(HIGHLIGHT_HOLE_D),
        # HIGHLIGHTING zone outline on the front silkscreen, between the strap holes
        "highlight_box": [m(-HIGHLIGHT_HALF_LEN), m(HIGHLIGHT_Y - HIGHLIGHT_HALF_W), m(HIGHLIGHT_HALF_LEN), m(HIGHLIGHT_Y + HIGHLIGHT_HALF_W)],
        "labels": [["+", m(jx - 1.6), m(jy + 1.27)], ["-", m(jx - 1.6), m(jy - 1.27)],
                   ["+", m(-jx + 1.6), m(jy + 1.27)], ["-", m(-jx + 1.6), m(jy - 1.27)],
                   ["HIGHLIGHTING", m(0), m(HIGHLIGHT_Y)]],
    }
    (build / "pcb-extras.js").write_text(OPEN_PCB + EXTRAS % json.dumps(extras))


# PCB document of the EasyEDA project; scripts re-open it because the editor may show another tab.
PCB_UUID = "952018c47f14b15c"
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
for (const [x, y] of E.highlight_holes) {
  const p = await eda.pcb_PrimitivePad.create(12, "T" + (++n), x, y, 0, ["ELLIPSE", E.highlight_hole, E.highlight_hole], "", ["ROUND", E.highlight_hole], 0, 0, 0, false);
  res.made.push("highlight hole:" + !!p);
}
const [x0, y0, x1, y1] = E.highlight_box;
try {
  const box = eda.pcb_MathPolygon.createPolygon([x0, y0, "L", x1, y0, x1, y1, x0, y1, x0, y0]);
  res.made.push("silk:" + !!(await eda.pcb_PrimitivePolyline.create("", 3, box, 6)));
} catch (e) { res.made.push("silk: " + e.message); }
const ALIGN_CENTER = 5; // EPCB_PrimitiveStringAlignMode.CENTER; the enum is not defined in bridge scripts
for (const [t, x, y] of E.labels) {
  try {
    const s = await eda.pcb_PrimitiveString.create(3, x, y, t, "default", t.length > 1 ? 30 : 40, 5, ALIGN_CENTER, 0, false, 0, false, false);
    res.made.push("text " + t + ":" + !!s);
  } catch (e) { res.made.push("text " + t + ": " + e.message); }
}
await eda.pcb_Document.zoomToBoardOutline();
return res;
"""

if __name__ == "__main__":
    main()
