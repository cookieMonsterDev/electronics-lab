"""Place the silkscreen designators so they do not overlap.

Usage: python3 place_labels.py SILK.json
  SILK.json is the output of easyeda/dump-silkscreen.js. Writes build/pcb-labels.js, which
  moves, resizes or hides each designator. The board marking is easyeda/board-marking.js.

Each designator goes inside its part outline, centred where the pads allow, so the mounted
part hides it. Parts too small for text between their pads get the free spot nearest them
instead: clear of copper pads, holes, part bodies, the HIGHLIGHTING zone, the board edge and
the labels placed before it.
A designator with no free spot is hidden; the BOM and pick-and-place still locate the part.
Text may cross vias: the rule set tents them (solder mask over the via), so silkscreen prints
on top of them.
"""
import json
import math
import sys
from pathlib import Path

from place_pcb import BOARD_R, BODY, OPEN_PCB, HIGHLIGHT_HALF_LEN, HIGHLIGHT_HALF_W, HIGHLIGHT_Y

MM = 0.0254  # mm per mil
TEXT_H = 0.8  # designator height (mm)
# The segment resistors sit 1.6 mm apart above the MCU, with a 1 mm gap to the displays.
# Smaller text lets all seven labels line up above their parts in that gap.
SMALL_TEXT_H = 0.65
SMALL_LABELS = {f"R{n}" for n in range(11, 18)}
TEXT_LINE = 0.15  # stroke width (mm), the JLCPCB minimum is 0.153 mm at 1 oz
CHAR_W = 0.65  # advance per character as a fraction of the height (measured 0.52-0.59), with margin
PAD_GAP, LABEL_GAP, BODY_GAP, EDGE_GAP = 0.15, 0.2, 0.05, 0.4
SEARCH_RADIUS = 3.5  # how far from its part a designator may move (mm)
GRID = 0.05  # candidate step (mm)
FINE_STEP = 0.01  # step of the centred candidates (mm)
MIN_INSIDE_H = 0.5  # smallest designator inside a part outline (mm); it is covered once mounted
SIZE_STEP = 0.05
OFF_CENTRE_WEIGHT = 1.0  # cost of 1 mm off the middle of the part's side, in mm of distance
ROTATED_PENALTY = 0.3  # cost of vertical text, in mm of distance

# The back's outer ring holds the curved marking (easyeda/board-marking.js); back-side
# labels stay inside this radius (mm).
MARKING_INNER_R = BOARD_R - 2.0


def label_height(des):
    return SMALL_TEXT_H if des in SMALL_LABELS else TEXT_H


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


def inside_marking_ring(r):
    return max(math.hypot(x, y) for x in (r[0], r[2]) for y in (r[1], r[3])) <= MARKING_INNER_R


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
    out["T"].append(rect(0, HIGHLIGHT_Y, 2 * HIGHLIGHT_HALF_LEN + 0.4, 2 * HIGHLIGHT_HALF_W + 0.4))
    return out


def rect_gap(a, b):
    """Edge-to-edge distance between two rectangles (0 when they touch or overlap)."""
    return math.hypot(max(a[0] - b[2], b[0] - a[2], 0), max(a[1] - b[3], b[1] - a[3], 0))


def score(body, r, rot):
    """Lower is better: close to the part, centred on one of its sides, horizontal text."""
    cx, cy = (body[0] + body[2]) / 2, (body[1] + body[3]) / 2
    lx, ly = (r[0] + r[2]) / 2, (r[1] + r[3]) / 2
    beside = r[2] <= body[0] or r[0] >= body[2]  # left or right of the part, else above or below
    off_centre = abs(ly - cy) if beside else abs(lx - cx)
    return rect_gap(r, body) + OFF_CENTRE_WEIGHT * off_centre + (ROTATED_PENALTY if rot else 0)


def candidates(body, w, h):
    """Label rectangles around a part, on a grid fine enough for the narrow gaps."""
    x0, y0, x1, y1 = grow(body, SEARCH_RADIUS)
    out = []
    for i in range(int((x1 - x0) / GRID) + 1):
        for j in range(int((y1 - y0) / GRID) + 1):
            r = rect(x0 + i * GRID, y0 + j * GRID, w, h)
            if not hits(r, grow(body, BODY_GAP)):
                out.append(r)
    # Centred on each side of the part at a fine step, so labels fit gaps the grid misses.
    cx, cy = (body[0] + body[2]) / 2, (body[1] + body[3]) / 2
    for k in range(int(SEARCH_RADIUS / FINE_STEP)):
        d = BODY_GAP + 0.001 + k * FINE_STEP
        out += [rect(cx, body[3] + d + h / 2, w, h), rect(cx, body[1] - d - h / 2, w, h),
                rect(body[0] - d - w / 2, cy, w, h), rect(body[2] + d + w / 2, cy, w, h)]
    return out


def place(data):
    blocked = obstacles(data)
    placed = {"T": [], "B": []}
    labels, hidden = {}, []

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
        own = grow(body, BODY_GAP)
        area = grow(body, SEARCH_RADIUS + text_size(des, label_height(des))[0])
        near = [o for o in blocked[side] + placed[side] if hits(o, area) and o != own]
        fits = inside_board if side == "T" else inside_marking_ring
        spot = inside_spot(des, body, near, fits) or outside_spot(des, body, near + [own], fits)
        if spot:
            labels[des] = spot[:4]
            placed[side].append(grow(spot[4], LABEL_GAP))
        else:
            hidden.append(des)
    return labels, hidden


def inside_spot(des, body, near, fits):
    """A label inside the part outline, so the part covers it once mounted: the largest
    size that fits clear of the pads and within `fits` (the side buttons reach the board
    edge), as close to the centre as possible. None if even the smallest size does not fit."""
    cx, cy = (body[0] + body[2]) / 2, (body[1] + body[3]) / 2
    points = [(body[0] + i * GRID, body[1] + j * GRID)
              for i in range(int((body[2] - body[0]) / GRID) + 1) for j in range(int((body[3] - body[1]) / GRID) + 1)]
    points.sort(key=lambda p: math.hypot(p[0] - cx, p[1] - cy))
    size = TEXT_H
    while size >= MIN_INSIDE_H - 1e-9:
        for rot in (0, 90):
            w, h = text_size(des, size)
            if rot == 90:
                w, h = h, w
            for x, y in points:
                r = rect(x, y, w, h)
                if r[0] >= body[0] and r[1] >= body[1] and r[2] <= body[2] and r[3] <= body[3] \
                        and fits(r) and not any(hits(r, o) for o in near):
                    return x, y, rot, size, r
        size -= SIZE_STEP
    return None


def outside_spot(des, body, near, fits):
    """The best label spot next to the part (see score)."""
    size = label_height(des)
    spot = None
    for rot in (0, 90):
        w, h = text_size(des, size)
        if rot == 90:
            w, h = h, w
        for r in candidates(body, w, h):
            if not fits(r) or any(hits(r, o) for o in near):
                continue
            cost = score(body, r, rot)
            if spot is None or cost < spot[0]:
                spot = (cost, r, rot)
    if spot is None:
        return None
    cost, r, rot = spot
    return (r[0] + r[2]) / 2, (r[1] + r[3]) / 2, rot, size, r


def main():
    with open(sys.argv[1]) as f:
        data = json.load(f)["result"]
    labels, hidden = place(data)
    m = lambda v: round(v / MM, 2)  # noqa: E731
    rows = [[data["parts"][d]["label"]["id"], m(x), m(y), rot, m(size)] for d, (x, y, rot, size) in labels.items()]
    rows += [[data["parts"][d]["label"]["id"], None, None, None, None] for d in hidden]
    js = LABELS_JS % (json.dumps(rows), m(TEXT_LINE))
    build = Path(__file__).parent / "build"
    build.mkdir(exist_ok=True)
    (build / "pcb-labels.js").write_text(OPEN_PCB + js)
    print(f"placed {len(labels)} designators, hidden {len(hidden)}: {' '.join(sorted(hidden)) or '-'}")


LABELS_JS = """const rows = %s;
const line = %s;
const res = { moved: 0, hidden: 0, failed: [] };
for (const [id, x, y, rotation, size] of rows) {
  const props = x === null
    ? { valueVisible: false }
    : { x, y, rotation, fontSize: size, lineWidth: line, alignMode: 5, valueVisible: true };
  if (await eda.pcb_PrimitiveAttribute.modify(id, props)) res[x === null ? "hidden" : "moved"]++;
  else res.failed.push(id);
}
return res;
"""

if __name__ == "__main__":
    main()
