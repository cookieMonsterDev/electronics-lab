"""Route the connections the EasyEDA autorouter left open, on a fine grid.

Usage: python3 route_missing.py COPPER.json
  COPPER.json is the output of easyeda/dump-copper.js. Writes build/route-missing.js,
  which adds the new tracks and vias. Run the DRC afterwards.

EasyEDA's router cannot be limited to a few connections: given a net list, it still
reroutes most of the board. This script routes each open connection on its own with a
shortest-path search over the signal layers, keeping the design-rule clearances.
"""
import heapq
import json
import math
import sys
from pathlib import Path

from place_pcb import BOARD_R, OPEN_PCB

MM = 0.0254  # mm per mil
GRID = 0.05  # search grid (mm)
TRACK_W = 0.127  # track width (mm), the rule-set default (easyeda/set-fine-rules.js)
VIA_D, VIA_HOLE = 0.45, 0.2  # via size (mm), the rule-set default
CLEARANCE = 0.127 + 0.03  # copper clearance plus a margin for the grid (mm)
EDGE_CLEARANCE = 0.3 + 0.05
HOLE_CLEARANCE = 0.3 + 0.05  # hole to hole (mm)
# Track to the edge of a pad's or mounting hole's drill (mm), well over the DRC's 0.18 mm. A via
# needs no extra keep-out: the copper clearance to its ring keeps tracks 0.25 mm from its drill.
TRACK_HOLE_CLEARANCE = 0.693 + 0.05
SLOT_CLEARANCE = 0.6 + 0.05  # copper to a footprint's slot region (peg hole) (mm), well over the DRC's 0.15 mm
VIA_COST = 40  # a via costs as much as 2 mm of track
MARGIN = 4.0  # search area around the two copper groups (mm)
RIP_COST = 400  # cost of crossing another net's track or via, which is then rerouted
MAX_ROUTES = 250  # give up after this many routes (rip-ups can cascade)
LAYERS = (1, 2, 16)  # top, bottom, inner 2; inner 1 (15) is the GND plane
# Nets joined through the plane: their vias reach it, so they are never routed, and their
# fanout stubs are never ripped up.
PLANE_NETS = {"GND"}


# --- geometry -----------------------------------------------------------------------------

def seg_dist(px, py, ax, ay, bx, by):
    dx, dy = bx - ax, by - ay
    t = 0.0 if dx == dy == 0 else max(0.0, min(1.0, ((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy)))
    return math.hypot(px - ax - t * dx, py - ay - t * dy)


class Shape:
    """A piece of copper: a capsule (track), circle (via, round pad) or rotated rectangle."""

    def __init__(self, net, layers, kind, data, hole=0.0, pid=None, is_via=False):
        self.net, self.layers, self.kind, self.data, self.hole, self.pid = net, layers, kind, data, hole, pid
        self.is_via = is_via

    def dist(self, x, y):
        """Distance from a point to the copper edge (negative inside)."""
        if self.kind == "seg":
            ax, ay, bx, by, w = self.data
            return seg_dist(x, y, ax, ay, bx, by) - w / 2
        if self.kind == "circle":
            cx, cy, r = self.data
            return math.hypot(x - cx, y - cy) - r
        cx, cy, hw, hh, rot = self.data
        c, s = math.cos(math.radians(rot)), math.sin(math.radians(rot))
        lx, ly = abs((x - cx) * c + (y - cy) * s) - hw, abs(-(x - cx) * s + (y - cy) * c) - hh
        return math.hypot(max(lx, 0), max(ly, 0)) + min(max(lx, ly), 0)

    def bbox(self):
        if self.kind == "seg":
            ax, ay, bx, by, w = self.data
            return min(ax, bx) - w / 2, min(ay, by) - w / 2, max(ax, bx) + w / 2, max(ay, by) + w / 2
        if self.kind == "circle":
            cx, cy, r = self.data
            return cx - r, cy - r, cx + r, cy + r
        cx, cy, hw, hh, _ = self.data
        r = math.hypot(hw, hh)
        return cx - r, cy - r, cx + r, cy + r


def load(data):
    shapes = []
    for pid, net, layer, ax, ay, bx, by, w in data["tracks"]:
        shapes.append(Shape(net, (layer,), "seg", (ax * MM, ay * MM, bx * MM, by * MM, w * MM), pid=pid))
    for pid, net, x, y, d, hole in data["vias"]:
        shapes.append(Shape(net, LAYERS, "circle", (x * MM, y * MM, d * MM / 2), hole * MM, pid=pid, is_via=True))
    for p in data["pads"]:
        kind, w = p["shape"][0], p["shape"][1] * MM
        h = p["shape"][2] * MM if kind in ("RECT", "OVAL") else w
        layers = LAYERS if p["layer"] == 12 else (p["layer"],)
        hole = p["hole"][1] * MM if p["hole"] else 0.0
        if kind == "ELLIPSE":
            s = Shape(p["net"], layers, "circle", (p["x"] * MM, p["y"] * MM, w / 2), hole)
        else:
            s = Shape(p["net"], layers, "rect", (p["x"] * MM, p["y"] * MM, w / 2, h / 2, p["rot"]), hole)
        shapes.append(s)
    # Slot regions belong to no net, so every net keeps clear of them. The rectangle is grown
    # so that the usual copper clearance check keeps SLOT_CLEARANCE from the slot.
    grow = SLOT_CLEARANCE - CLEARANCE
    for left, bottom, right, top in data.get("slots", []):
        cx, cy = (left + right) / 2 * MM, (bottom + top) / 2 * MM
        hw, hh = (right - left) / 2 * MM + grow, (top - bottom) / 2 * MM + grow
        shapes.append(Shape("", LAYERS, "rect", (cx, cy, hw, hh, 0)))
    return shapes


def touches(a, b):
    if a.net != b.net or not set(a.layers) & set(b.layers):
        return False
    if a.kind == "seg":
        a, b = b, a
    if b.kind == "seg":
        # A track touches when any point along it reaches the other shape, not only its ends:
        # tracks often run through a via or across a pad.
        ax, ay, bx, by, w = b.data
        n = max(int(math.hypot(bx - ax, by - ay) / 0.05), 1)
        if any(a.dist(ax + (bx - ax) * k / n, ay + (by - ay) * k / n) <= w / 2 + 0.01 for k in range(n + 1)):
            return True
        return a.kind == "seg" and min(b.dist(a.data[0], a.data[1]), b.dist(a.data[2], a.data[3])) <= a.data[4] / 2 + 0.01
    if a.kind == "circle":
        return b.dist(a.data[0], a.data[1]) <= a.data[2] + 0.01
    if b.kind == "circle":
        return a.dist(b.data[0], b.data[1]) <= b.data[2] + 0.01
    return a.dist(b.data[0], b.data[1]) <= 0 or b.dist(a.data[0], a.data[1]) <= 0


def group_of(seed, shapes):
    """All copper of seed's net that connects to seed."""
    same = [s for s in shapes if s.net == seed.net]
    group, todo = {id(seed)}, [seed]
    while todo:
        cur = todo.pop()
        for s in same:
            if id(s) not in group and touches(cur, s):
                group.add(id(s))
                todo.append(s)
    return [s for s in same if id(s) in group]


# --- search -------------------------------------------------------------------------------

def route(start_group, goal_group, shapes, net, soft=False):
    """Shortest path between two copper groups: a list of (layer, x, y) and the set of
    other-net tracks and vias it crosses. Only with soft=True may it cross any (at RIP_COST
    each); they must then be ripped up and rerouted."""
    boxes = [s.bbox() for s in start_group + goal_group]
    x0 = max(min(b[0] for b in boxes) - MARGIN, -BOARD_R)
    y0 = max(min(b[1] for b in boxes) - MARGIN, -BOARD_R)
    x1 = min(max(b[2] for b in boxes) + MARGIN, BOARD_R)
    y1 = min(max(b[3] for b in boxes) + MARGIN, BOARD_R)
    nx, ny = int((x1 - x0) / GRID) + 1, int((y1 - y0) / GRID) + 1
    xy = lambda i, j: (x0 + i * GRID, y0 + j * GRID)  # noqa: E731

    track_block = {layer: bytearray(nx * ny) for layer in LAYERS}
    via_block = bytearray(nx * ny)
    for j in range(ny):
        for i in range(nx):
            x, y = xy(i, j)
            if math.hypot(x, y) > BOARD_R - EDGE_CLEARANCE - TRACK_W / 2:
                for layer in LAYERS:
                    track_block[layer][j * nx + i] = 1
            if math.hypot(x, y) > BOARD_R - EDGE_CLEARANCE - VIA_D / 2:
                via_block[j * nx + i] = 1
    soft_cover, soft_via = {}, {}  # cell -> indexes of crossable shapes there
    reach = CLEARANCE + VIA_D / 2 + 0.1
    for index, s in enumerate(shapes):
        bx0, by0, bx1, by1 = s.bbox()
        i0, i1 = max(int((bx0 - reach - x0) / GRID), 0), min(int((bx1 + reach - x0) / GRID) + 1, nx - 1)
        j0, j1 = max(int((by0 - reach - y0) / GRID), 0), min(int((by1 + reach - y0) / GRID) + 1, ny - 1)
        foreign = s.net != net
        crossable = soft and foreign and s.pid is not None and s.net not in PLANE_NETS
        for j in range(j0, j1 + 1):
            for i in range(i0, i1 + 1):
                x, y = xy(i, j)
                d = s.dist(x, y)
                k = j * nx + i
                if crossable:
                    if d < CLEARANCE + TRACK_W / 2:
                        for layer in s.layers:
                            soft_cover.setdefault((layer, k), []).append(index)
                    if d < CLEARANCE + VIA_D / 2:
                        soft_via.setdefault(k, []).append(index)
                elif foreign:
                    if d < CLEARANCE + TRACK_W / 2:
                        for layer in s.layers:
                            track_block[layer][k] = 1
                    if d < CLEARANCE + VIA_D / 2:
                        via_block[k] = 1
                if s.hole and foreign and not s.is_via:
                    to_hole = math.hypot(x - s.data[0], y - s.data[1]) - s.hole / 2
                    if to_hole < TRACK_HOLE_CLEARANCE + TRACK_W / 2:
                        for layer in LAYERS:
                            track_block[layer][k] = 1
                if s.hole and math.hypot(x - s.data[0], y - s.data[1]) < s.hole / 2 + HOLE_CLEARANCE + VIA_HOLE / 2:
                    via_block[k] = 1

    def cells_in(group):
        out = set()
        for s in group:
            bx0, by0, bx1, by1 = s.bbox()
            for j in range(max(int((by0 - y0) / GRID), 0), min(int((by1 - y0) / GRID) + 1, ny - 1) + 1):
                for i in range(max(int((bx0 - x0) / GRID), 0), min(int((bx1 - x0) / GRID) + 1, nx - 1) + 1):
                    x, y = xy(i, j)
                    if s.dist(x, y) <= -TRACK_W / 4:
                        for layer in s.layers:
                            if not track_block[layer][j * nx + i]:
                                out.add((layer, i, j))
        return out

    starts, goals = cells_in(start_group), cells_in(goal_group)
    if not starts or not goals:
        return None, set()
    gx = [c[1] for c in goals]
    gy = [c[2] for c in goals]
    gbox = (min(gx), min(gy), max(gx), max(gy))

    def h(i, j):  # distance to the goal cells' bounding box, never overestimates
        return math.hypot(max(gbox[0] - i, 0, i - gbox[2]), max(gbox[1] - j, 0, j - gbox[3]))

    def crossing_cost(indexes):
        return RIP_COST if indexes else 0

    dist, prev, heap = {}, {}, []
    for c in starts:
        dist[c] = 0.0
        heapq.heappush(heap, (h(c[1], c[2]), 0.0, c))
    steps = [(di, dj, math.hypot(di, dj)) for di in (-1, 0, 1) for dj in (-1, 0, 1) if di or dj]
    while heap:
        _, g, cur = heapq.heappop(heap)
        if g > dist.get(cur, math.inf):
            continue
        if cur in goals:
            path = [cur]
            while path[-1] in prev:
                path.append(prev[path[-1]])
            path.reverse()
            crossed = set()
            for a, b in zip(path, path[1:]):
                if a[0] != b[0]:
                    crossed.update(soft_via.get(a[2] * nx + a[1], []))
            for layer, i, j in path:
                crossed.update(soft_cover.get((layer, j * nx + i), []))
            return [(layer, *xy(i, j)) for layer, i, j in path], {shapes[c] for c in crossed}
        layer, i, j = cur
        moves = []
        for di, dj, cost in steps:
            ni, nj = i + di, j + dj
            if 0 <= ni < nx and 0 <= nj < ny and not track_block[layer][nj * nx + ni]:
                moves.append(((layer, ni, nj), cost + crossing_cost(soft_cover.get((layer, nj * nx + ni)))))
        if not via_block[j * nx + i]:
            for other in LAYERS:
                if other != layer and not track_block[other][j * nx + i]:
                    moves.append(((other, i, j), VIA_COST + crossing_cost(soft_via.get(j * nx + i))))
        for nxt, cost in moves:
            ng = g + cost
            if ng < dist.get(nxt, math.inf):
                dist[nxt], prev[nxt] = ng, cur
                heapq.heappush(heap, (ng + h(nxt[1], nxt[2]), ng, nxt))
    return None, set()


def to_primitives(path):
    """Turn grid cells into straight track segments and vias."""
    tracks, vias = [], []
    run = [path[0]]
    for a, b in zip(path, path[1:]):
        if a[0] != b[0]:
            vias.append((a[1], a[2]))
            if len(run) > 1:
                tracks.append((run[0][0], run[0][1], run[0][2], run[-1][1], run[-1][2]))
            run = [b]
            continue
        if len(run) > 1:
            d0 = (round((run[-1][1] - run[-2][1]) / GRID), round((run[-1][2] - run[-2][2]) / GRID))
            d1 = (round((b[1] - a[1]) / GRID), round((b[2] - a[2]) / GRID))
            if d0 != d1:
                tracks.append((run[0][0], run[0][1], run[0][2], run[-1][1], run[-1][2]))
                run = [run[-1]]
        run.append(b)
    if len(run) > 1:
        tracks.append((run[0][0], run[0][1], run[0][2], run[-1][1], run[-1][2]))
    return tracks, vias


def groups_of(net, shapes):
    """The separate copper islands of a net."""
    left = [s for s in shapes if s.net == net]
    out = []
    while left:
        group = group_of(left[0], shapes)
        ids = {id(g) for g in group}
        out.append(group)
        left = [s for s in left if id(s) not in ids]
    return out


def main():
    with open(sys.argv[1]) as f:
        data = json.load(f)["result"]
    shapes = load(data)
    original = {id(s) for s in shapes}
    nets = sorted({s.net for s in shapes if s.net and s.net not in PLANE_NETS})
    todo = [n for n in nets if len(groups_of(n, shapes)) > 1]
    print("open nets:", ", ".join(f"{n} ({len(groups_of(n, shapes))} islands)" for n in todo))
    ripped, routes = [], 0
    while todo and routes < MAX_ROUTES:
        net = todo[0]
        islands = groups_of(net, shapes)
        if len(islands) == 1:
            todo.pop(0)
            continue
        # Join the largest island to the rest of the net.
        islands.sort(key=len, reverse=True)
        start, goal = islands[0], [s for g in islands[1:] for s in g]
        routes += 1
        path, _ = route(start, goal, shapes, net)
        if not path:
            path, crossed = route(start, goal, shapes, net, soft=True)
            if not path:
                print(f"{net}: NO ROUTE even with rip-up")
                todo.pop(0)
                continue
            for c in crossed:
                shapes.remove(c)
                if c.pid:
                    ripped.append(c)
                if c.net not in todo:
                    todo.append(c.net)
            print(f"{net}: ripped up {len(crossed)} pieces of " + ", ".join(sorted({c.net for c in crossed})))
            path, _ = route(start, goal, shapes, net)
            if not path:
                print(f"{net}: NO ROUTE after rip-up")
                todo.pop(0)
                continue
        tracks, vias = to_primitives(path)
        length = sum(math.hypot(t[3] - t[1], t[4] - t[2]) for t in tracks)
        print(f"{net}: {len(tracks)} segments, {len(vias)} vias, {length:.1f} mm")
        for layer, ax, ay, bx, by in tracks:
            shapes.append(Shape(net, (layer,), "seg", (ax, ay, bx, by, TRACK_W)))
        for x, y in vias:
            shapes.append(Shape(net, LAYERS, "circle", (x, y, VIA_D / 2), VIA_HOLE, is_via=True))
    still_open = [n for n in nets if len(groups_of(n, shapes)) > 1]

    added = [s for s in shapes if id(s) not in original]
    new_tracks = [[s.net, s.layers[0], *(round(v / MM, 2) for v in s.data[:4])] for s in added if s.kind == "seg"]
    new_vias = [[s.net, round(s.data[0] / MM, 2), round(s.data[1] / MM, 2)] for s in added if s.kind == "circle"]
    gone_tracks = [s.pid for s in ripped if s.kind == "seg"]
    gone_vias = [s.pid for s in ripped if s.kind == "circle"]
    js = ROUTE_JS % (json.dumps(gone_tracks), json.dumps(gone_vias), json.dumps(new_tracks), json.dumps(new_vias),
                     round(TRACK_W / MM, 3), round(VIA_HOLE / MM, 3), round(VIA_D / MM, 3))
    (Path(__file__).parent / "build" / "route-missing.js").write_text(OPEN_PCB + js)
    print(f"{routes} routes; remove {len(gone_tracks)} tracks, {len(gone_vias)} vias; "
          f"add {len(new_tracks)} tracks, {len(new_vias)} vias")
    if still_open:
        sys.exit("still open: " + ", ".join(still_open))


ROUTE_JS = """const [goneTracks, goneVias, tracks, vias, width, hole, diameter] = [%s, %s, %s, %s, %s, %s, %s];
const res = { removed: 0, tracks: 0, vias: 0 };
if (goneTracks.length && await eda.pcb_PrimitiveLine.delete(goneTracks)) res.removed += goneTracks.length;
if (goneVias.length && await eda.pcb_PrimitiveVia.delete(goneVias)) res.removed += goneVias.length;
for (const [net, layer, ax, ay, bx, by] of tracks) {
  if (await eda.pcb_PrimitiveLine.create(net, layer, ax, ay, bx, by, width)) res.tracks++;
}
for (const [net, x, y] of vias) {
  if (await eda.pcb_PrimitiveVia.create(net, x, y, hole, diameter)) res.vias++;
}
return res;
"""

if __name__ == "__main__":
    main()
