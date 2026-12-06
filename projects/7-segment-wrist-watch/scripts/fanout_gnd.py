"""Give every GND pad a via to the inner GND plane, before the autorouter runs.

Usage: python3 fanout_gnd.py COPPER.json
  COPPER.json is the output of easyeda/dump-copper.js on a board without tracks.
  Writes build/fanout-gnd.js, which adds a short track and a via next to each SMD GND pad,
  plus thermal vias in the MCU's exposed pad. The autorouter then skips GND, and the
  GND pour on inner layer 1 (easyeda/pour-and-drc.js) connects all the vias.
"""
import json
import math
import sys
from pathlib import Path

from place_pcb import BOARD_R, OPEN_PCB
from route_missing import EDGE_CLEARANCE, HOLE_CLEARANCE, LAYERS, MM, VIA_D, VIA_HOLE, Shape, load

TRACK_W = 0.25  # stub width (mm)
CLEARANCE = 0.127 + 0.05  # copper clearance plus a margin (mm)
# Thermal vias sit at (±offset, ±offset) from the pad centre; the first offset that clears the
# parts on the other side is used (mm).
EXPOSED_PAD_VIA_OFFSETS = (1.4, 1.2, 1.0, 0.8, 0.6)
# Fine-pitch pins (the MCU's) need the space in front of them to escape: no new via
# within this distance of them (mm).
FINE_PITCH_PAD_W = 0.35
ESCAPE_CLEARANCE = 0.8
DIRECTIONS = 24  # candidate directions around each pad
STEP = 0.05  # distance step and stub sampling step (mm)


def fine_pitch(shape):
    return shape.kind == "rect" and min(shape.data[2], shape.data[3]) * 2 < FINE_PITCH_PAD_W


def via_fits(x, y, shapes, net, host=None):
    """Whether a via of the net fits at (x, y); host is a pad the via may sit inside."""
    if math.hypot(x, y) > BOARD_R - EDGE_CLEARANCE - VIA_D / 2:
        return False
    for s in shapes:
        if s is host:
            continue
        d = s.dist(x, y)
        if s.net != net and d < (ESCAPE_CLEARANCE if fine_pitch(s) else CLEARANCE) + VIA_D / 2:
            return False
        if s.net == net and s.kind == "rect" and d < 0:
            return False  # keep vias out of the other GND pads
        if s.hole and math.hypot(x - s.data[0], y - s.data[1]) < s.hole / 2 + HOLE_CLEARANCE + VIA_HOLE / 2:
            return False
    return True


def stub_fits(pad, x, y, shapes, layer):
    px, py = pad.data[0], pad.data[1]
    n = max(int(math.hypot(x - px, y - py) / STEP), 1)
    # Only the part outside the pad counts: some footprint pads already sit within the keep-out
    # of their own slot regions.
    points = [(px + (x - px) * k / n, py + (y - py) * k / n) for k in range(n + 1)]
    points = [(qx, qy) for qx, qy in points if pad.dist(qx, qy) > 0]
    for s in shapes:
        if s.net == pad.net or layer not in s.layers:
            continue
        if any(s.dist(qx, qy) < CLEARANCE + TRACK_W / 2 for qx, qy in points):
            return False
    return True


def fanout(pad, shapes):
    """The closest via position the pad can reach with a straight stub, or None."""
    layer = pad.layers[0]
    reach = math.hypot(pad.data[2], pad.data[3]) if pad.kind == "rect" else pad.data[2]
    px, py = pad.data[0], pad.data[1]
    for k in range(int(3.0 / STEP)):
        dist = reach + VIA_D / 2 + k * STEP
        for a in range(DIRECTIONS):
            angle = 2 * math.pi * a / DIRECTIONS
            x, y = px + dist * math.cos(angle), py + dist * math.sin(angle)
            if via_fits(x, y, shapes, pad.net) and stub_fits(pad, x, y, shapes, layer):
                return x, y
    return None


def join_target(pad, exposed, vias, shapes):
    """A point on existing GND copper that the pad can reach with a straight stub, or None:
    first the exposed pad (for the MCU's own GND pins), then the closest fanout vias."""
    layer = pad.layers[0]
    px, py = pad.data[0], pad.data[1]
    if layer in exposed.layers:
        cx, cy, hw, hh, _ = exposed.data
        inset = TRACK_W
        x = min(max(px, cx - hw + inset), cx + hw - inset)
        y = min(max(py, cy - hh + inset), cy + hh - inset)
        if math.hypot(x - px, y - py) < 1.5 and stub_fits(pad, x, y, shapes, layer):
            return x, y
    for x, y in sorted(vias, key=lambda v: math.hypot(v[0] - px, v[1] - py)):
        if math.hypot(x - px, y - py) > 3.0:
            break
        if stub_fits(pad, x, y, shapes, layer):
            return x, y
    return None


def main():
    with open(sys.argv[1]) as f:
        data = json.load(f)["result"]
    shapes = load(data)
    pads = [s for s in shapes if s.net == "GND" and s.kind in ("rect", "circle") and len(s.layers) == 1]
    tracks, vias, failed = [], [], []

    def add_via(x, y):
        vias.append((x, y))
        shapes.append(Shape("GND", LAYERS, "circle", (x, y, VIA_D / 2), VIA_HOLE))

    exposed = max(pads, key=lambda p: p.data[2] if p.kind == "rect" else 0)
    for dx in (-1, 1):
        for dy in (-1, 1):
            for offset in EXPOSED_PAD_VIA_OFFSETS:
                x, y = exposed.data[0] + dx * offset, exposed.data[1] + dy * offset
                if via_fits(x, y, shapes, exposed.net, host=exposed):
                    add_via(x, y)
                    break
            else:
                print(f"no thermal via fits at corner ({dx}, {dy}) of the exposed pad")
    for pad in pads:
        if pad is exposed:
            continue
        layer = pad.layers[0]
        # The MCU's own GND pins join its exposed pad; other pads get a via, or failing
        # that join a nearby GND via.
        spot = join_target(pad, exposed, [], shapes) if fine_pitch(pad) else None
        if spot is None:
            spot = fanout(pad, shapes)
            if spot is not None:
                add_via(*spot)
            else:
                spot = join_target(pad, exposed, vias, shapes)
        if spot is None:
            failed.append(pad)
            continue
        tracks.append((layer, pad.data[0], pad.data[1], *spot))
        shapes.append(Shape("GND", (layer,), "seg", (pad.data[0], pad.data[1], *spot, TRACK_W)))

    js = FANOUT_JS % (json.dumps([[layer, *(round(v / MM, 2) for v in xy)] for layer, *xy in tracks]),
                      json.dumps([[round(x / MM, 2), round(y / MM, 2)] for x, y in vias]),
                      round(TRACK_W / MM, 3), round(VIA_HOLE / MM, 3), round(VIA_D / MM, 3))
    (Path(__file__).parent / "build" / "fanout-gnd.js").write_text(OPEN_PCB + js)
    print(f"{len(tracks)} stubs, {len(vias)} vias")
    if failed:
        sys.exit("no via spot for GND pads at " + ", ".join(f"({p.data[0]:.2f}, {p.data[1]:.2f})" for p in failed))


FANOUT_JS = """const [tracks, vias, width, hole, diameter] = [%s, %s, %s, %s, %s];
const res = { tracks: 0, vias: 0 };
for (const [layer, ax, ay, bx, by] of tracks) {
  if (await eda.pcb_PrimitiveLine.create("GND", layer, ax, ay, bx, by, width)) res.tracks++;
}
for (const [x, y] of vias) {
  if (await eda.pcb_PrimitiveVia.create("GND", x, y, hole, diameter)) res.vias++;
}
await eda.pcb_Document.save();
return res;
"""

if __name__ == "__main__":
    main()
