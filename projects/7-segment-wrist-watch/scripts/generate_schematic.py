"""Generate EasyEDA bridge JS chunks that build the schematic from circuit_spec.py.

build/place-N.js: create the components (with designators) of one chunk of parts.
build/wire-N.js:  add a named wire stub to every mapped pin of one chunk of parts.
Wires with the same name are connected, so the stubs alone define the netlist.
"""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from circuit_spec import DEVICE_OVERRIDES, NO_BOM, PARTS  # noqa: E402

OUT = Path(__file__).parent / "build"
OUT.mkdir(exist_ok=True)
# Each bridge call times out after 30 s; 6 library lookups and placements fit comfortably.
CHUNK = 6
STUB = 10

items = list(PARTS.items())
chunks = [items[i:i + CHUNK] for i in range(0, len(items), CHUNK)]

# Schematic page of the EasyEDA project; scripts re-open it because the editor may show another tab.
SCHEMATIC_PAGE_UUID = "1ae4f5372711f7fa"
OPEN_PAGE = """await eda.dmt_EditorControl.openDocument("%s");
await new Promise(r => setTimeout(r, 800));
""" % SCHEMATIC_PAGE_UUID

PLACE = OPEN_PAGE + """const parts = %s;
const noBom = %s;
const overrides = %s;
const done = [];
for (const [des, lcsc, x, y] of parts) {
  const d = des in overrides
    ? { libraryUuid: overrides[des][0], uuid: overrides[des][1] }
    : await eda.lib_Device.getByLcscIds(lcsc, undefined, false);
  if (!d) { done.push(des + ": lookup failed"); continue; }
  const c = await eda.sch_PrimitiveComponent.create({ libraryUuid: d.libraryUuid, uuid: d.uuid }, x, y);
  if (!c) { done.push(des + ": create failed"); continue; }
  await eda.sch_PrimitiveComponent.modify(c.getState_PrimitiveId(), noBom.includes(des) ? { designator: des, addIntoBom: false } : { designator: des });
  done.push(des);
}
return done;
"""

WIRE = OPEN_PAGE + """const nets = %s;
const stub = %d;
const dir = { 0: [1, 0], 90: [0, 1], 180: [-1, 0], 270: [0, -1] };
const all = await eda.sch_PrimitiveComponent.getAll();
const out = [];
for (const [des, map] of Object.entries(nets)) {
  const c = all.find(v => v.getState_Designator() === des);
  if (!c) { out.push(des + ": not found"); continue; }
  const pins = await eda.sch_PrimitiveComponent.getAllPinsByPrimitiveId(c.getState_PrimitiveId());
  let n = 0;
  for (const p of pins) {
    const net = map[p.getState_PinNumber()];
    if (!net) continue;
    const r = ((Math.round(p.getState_Rotation()) %% 360) + 360) %% 360;
    const [dx, dy] = dir[r] || [1, 0];
    const x = p.getState_X(), y = p.getState_Y();
    const w = await eda.sch_PrimitiveWire.create([x, y, x + dx * stub, y + dy * stub], net);
    if (w) n++;
  }
  const want = Object.keys(map).length;
  out.push(des + ": " + n + "/" + want);
}
return out;
"""

for i, chunk in enumerate(chunks):
    rows = [[des, lcsc, x, y] for des, (lcsc, x, y, _) in chunk]
    (OUT / f"place-{i}.js").write_text(PLACE % (json.dumps(rows), json.dumps(sorted(NO_BOM)), json.dumps(DEVICE_OVERRIDES)))
    nets = {des: pins for des, (_, _, _, pins) in chunk}
    (OUT / f"wire-{i}.js").write_text(WIRE % (json.dumps(nets), STUB))

print(len(items), "parts in", len(chunks), "chunks")
