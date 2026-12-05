"""Place the silkscreen designators so they do not overlap, and add the board marking.

Usage: python3 place_labels.py SILK.json
  SILK.json is the output of easyeda/dump-silkscreen.js. Writes build/pcb-labels.js, which
  moves, resizes or hides each designator and writes the marking on the back silkscreen.

Each designator goes to the free spot nearest its part: clear of copper pads, holes,
vias, part bodies, the HIGHLIGHTING zone, the board edge and the labels placed before it.
A designator with no free spot is hidden; the BOM and pick-and-place still locate the part.
"""
import json
import math
import sys
from pathlib import Path

from place_pcb import BOARD_R, BODY, OPEN_PCB, TUBE_HALF_LEN, TUBE_HALF_W, TUBE_Y

MM = 0.0254  # mm per mil
TEXT_H = 0.8  # designator height (mm)
TEXT_LINE = 0.15  # stroke width (mm), the JLCPCB minimum is 0.153 mm at 1 oz
CHAR_W = 0.65  # advance per character as a fraction of the height (measured 0.52-0.59), with margin
PAD_GAP, LABEL_GAP, BODY_GAP, EDGE_GAP = 0.15, 0.2, 0.05, 0.4
SEARCH_RADIUS = 3.5  # how far from its part a designator may move (mm)

MARKING = ["name: 7-segment wrist watch", "author: cookieMonsterDev", "version: 1.0"]
MARKING_H = 0.8  # the back is crowded with vias; 0.8 mm is the smallest legible size at JLCPCB
MARKING_SPACING = 1.4  # line pitch as a fraction of the height
# Where the marking may go on the back, best first: centre points of the block (mm). The
# bottom band is preferred, nearest the 6 o'clock axis.
MARKING_SPOTS = sorted(
    [(x / 10, y / 10) for x in range(-60, 61, 2) for y in list(range(-190, -129, 2)) + list(range(130, 191, 2))],
    key=lambda p: (p[1] > 0, abs(p[0]) + abs(abs(p[1]) - 17.0)),
)


def text_size(text, height):
    return len(text) * height * CHAR_W + TEXT_LINE, height + TEXT_LINE


def rect(cx, cy, w, h):
    return (cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2)


def grow(r, d):
    return (r[0] - d, r[1] - d, r[2] + d, r[3] + d)


def hits(a, b):
    return a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]


def rotated_rect(cx, cy, w, h, rot):
    """Axis-aligned bounds of a w x h rectangle rotated by rot degrees."""
    c, s = abs(math.cos(math.radians(rot))), abs(math.sin(math.radians(rot)))
    return rect(cx, cy, w * c + h * s, w * s + h * c)


def inside_board(r):
    far = max(math.hypot(x, y) for x in (r[0], r[2]) for y in (r[1], r[3]))
    return far <= BOARD_R - EDGE_GAP


def pad_rect(pad):
    shape = pad["shape"]
    w, h = (shape[1], shape[2]) if shape[0] in ("RECT", "OVAL") else (shape[1], shape[1])
    return rotated_rect(pad["x"] * MM, pad["y"] * MM, w * MM, h * MM, pad["rot"])


def body_rect(des, part):
    """Part outline: its pads, or the real body size where that is larger."""
    pads = [pad_rect(p) for p in part["pads"]]
    r = (min(p[0] for p in pads), min(p[1] for p in pads), max(p[2] for p in pads), max(p[3] for p in pads))
    key = "DS" if des.startswith("DS") else des
    if key in BODY:
        hw, hh = BODY[key]
        b = rotated_rect(part["x"] * MM, part["y"] * MM, 2 * hw, 2 * hh, part["rot"])
        r = (min(r[0], b[0]), min(r[1], b[1]), max(r[2], b[2]), max(r[3], b[3]))
    return r


def obstacles(data):
    """Rectangles each silkscreen side must avoid, keyed by side ("T" or "B")."""
    side_of = {1: "T", 2: "B"}
    out = {"T": [], "B": []}
    for des, part in data["parts"].items():
        out[side_of[part["layer"]]].append(grow(body_rect(des, part), BODY_GAP))
        for pad in part["pads"]:
            sides = "TB" if pad["layer"] == 12 else side_of[pad["layer"]]
            for s in sides:
                out[s].append(grow(pad_rect(pad), PAD_GAP))
    for pad in data["freePads"]:
        for s in "TB":
            out[s].append(grow(pad_rect({**pad, "rot": 0}), PAD_GAP))
    for x, y, d in data["vias"]:
        for s in "TB":
            out[s].append(grow(rect(x * MM, y * MM, d * MM, d * MM), PAD_GAP))
    out["T"].append(rect(0, TUBE_Y, 2 * TUBE_HALF_LEN + 0.4, 2 * TUBE_HALF_W + 0.4))
    return out


def gap_to(body, x, y):
    """Distance from a point to a rectangle (0 inside it)."""
    return math.hypot(max(body[0] - x, 0, x - body[2]), max(body[1] - y, 0, y - body[3]))


def candidates(body):
    """Label centres around a part, nearest its outline first, on a 0.1 mm grid."""
    x0, y0, x1, y1 = grow(body, SEARCH_RADIUS)
    points = [(x0 + i * 0.1, y0 + j * 0.1) for i in range(int((x1 - x0) / 0.1) + 1) for j in range(int((y1 - y0) / 0.1) + 1)]
    cx, cy = (body[0] + body[2]) / 2, (body[1] + body[3]) / 2
    return sorted(points, key=lambda p: (round(gap_to(body, *p), 1), math.hypot(p[0] - cx, p[1] - cy)))


def place(data):
    blocked = obstacles(data)
    placed = {"T": [], "B": []}
    labels, hidden = {}, []

    # The marking first, so designators fit around it.
    widths = [text_size(t, MARKING_H) for t in MARKING]
    block_w, block_h = max(w for w, _ in widths), len(MARKING) * MARKING_H * MARKING_SPACING
    marking = None
    for x, y in MARKING_SPOTS:
        r = rect(x, y, block_w, block_h)
        if inside_board(r) and not any(hits(r, o) for o in blocked["B"]):
            marking = (x, y)
            placed["B"].append(grow(r, LABEL_GAP))
            break

    # Big parts first; among the rest, the most crowded first.
    def priority(item):
        des, part = item
        body = body_rect(des, part)
        side = "T" if part["layer"] == 1 else "B"
        near = sum(hits(grow(body, 2.0), o) for o in blocked[side])
        return (-(body[2] - body[0]) * (body[3] - body[1]), -near)

    for des, part in sorted(data["parts"].items(), key=priority):
        side = "T" if part["layer"] == 1 else "B"
        body = body_rect(des, part)
        area = grow(body, SEARCH_RADIUS + text_size(des, TEXT_H)[0])
        near = [o for o in blocked[side] + placed[side] if hits(o, area)]
        spot = None
        for rot in (0, 90):
            w, h = text_size(des, TEXT_H)
            if rot == 90:
                w, h = h, w
            for x, y in candidates(body):
                r = rect(x, y, w, h)
                if not inside_board(r) or any(hits(r, o) for o in near):
                    continue
                d = gap_to(body, x, y)
                if spot is None or d < spot[3] - 0.3:  # prefer horizontal unless clearly closer
                    spot = (x, y, rot, d, r)
                break
        if spot:
            labels[des] = spot[:3]
            placed[side].append(grow(spot[4], LABEL_GAP))
        else:
            hidden.append(des)
    return labels, hidden, marking


def main():
    with open(sys.argv[1]) as f:
        data = json.load(f)["result"]
    labels, hidden, marking = place(data)
    m = lambda v: round(v / MM, 2)  # noqa: E731
    rows = [[data["parts"][d]["label"]["id"], m(x), m(y), rot] for d, (x, y, rot) in labels.items()]
    rows += [[data["parts"][d]["label"]["id"], None, None, None] for d in hidden]
    marking_rows = []
    if marking:
        x, y = marking
        top = y + (len(MARKING) - 1) * MARKING_H * MARKING_SPACING / 2
        marking_rows = [[t, m(x), m(top - i * MARKING_H * MARKING_SPACING)] for i, t in enumerate(MARKING)]
    js = LABELS_JS % (json.dumps(rows), json.dumps(marking_rows), m(TEXT_H), m(TEXT_LINE), m(MARKING_H), json.dumps(MARKING))
    build = Path(__file__).parent / "build"
    build.mkdir(exist_ok=True)
    (build / "pcb-labels.js").write_text(OPEN_PCB + js)
    print(f"placed {len(labels)} designators, hidden {len(hidden)}: {' '.join(sorted(hidden)) or '-'}")
    print(f"marking: {'at ' + str(marking) if marking else 'NO FREE SPOT'}")


LABELS_JS = """const rows = %s;
const marking = %s;
const [size, line, markSize, markText] = [%s, %s, %s, %s];
const res = { moved: 0, hidden: 0, failed: [] };
for (const [id, x, y, rotation] of rows) {
  const props = x === null
    ? { valueVisible: false }
    : { x, y, rotation, fontSize: size, lineWidth: line, alignMode: 5, valueVisible: true };
  if (await eda.pcb_PrimitiveAttribute.modify(id, props)) res[x === null ? "hidden" : "moved"]++;
  else res.failed.push(id);
}
// Replace an earlier marking on the back silkscreen.
const old = (await eda.pcb_PrimitiveString.getAll(4)).filter(s => markText.includes(s.getState_Text()));
if (old.length) await eda.pcb_PrimitiveString.delete(old.map(s => s.getState_PrimitiveId()));
res.marking = 0;
for (const [text, x, y] of marking) {
  // Back-side text is mirrored so it reads correctly when the board is turned over.
  if (await eda.pcb_PrimitiveString.create(4, x, y, text, "default", markSize, line, 5, 0, false, 0, true, false)) res.marking++;
}
return res;
"""

if __name__ == "__main__":
    main()
