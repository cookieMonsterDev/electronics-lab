// Returns all copper for fanout_gnd.py and route_missing.py: tracks, vias, pads (with nets), holes, the
// footprints' slot regions (peg holes) and the unrouted connections. Lengths are in mil.
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 1500));
const tracks = (await eda.pcb_PrimitiveLine.getAll()).filter(t => [1, 2, 15, 16].includes(t.getState_Layer()))
  .map(t => [t.getState_PrimitiveId(), t.getState_Net(), t.getState_Layer(), t.getState_StartX(), t.getState_StartY(), t.getState_EndX(), t.getState_EndY(), t.getState_LineWidth()]);
const vias = (await eda.pcb_PrimitiveVia.getAll())
  .map(v => [v.getState_PrimitiveId(), v.getState_Net(), v.getState_X(), v.getState_Y(), v.getState_Diameter(), v.getState_HoleDiameter()]);
const pads = [];
for (const c of await eda.pcb_PrimitiveComponent.getAll()) {
  for (const p of (await eda.pcb_PrimitiveComponent.getAllPinsByPrimitiveId(c.getState_PrimitiveId())) || []) {
    pads.push({ id: p.getState_PrimitiveId(), net: p.getState_Net(), x: p.getState_X(), y: p.getState_Y(), layer: p.getState_Layer(), rot: p.getState_Rotation(), shape: p.getState_Pad(), hole: p.getState_Hole?.() ?? null });
  }
}
for (const p of (await eda.pcb_PrimitivePad.getAll()).filter(p => /^[HT]\d+$/.test(p.getState_PadNumber()))) {
  pads.push({ id: p.getState_PrimitiveId(), net: p.getState_Net(), x: p.getState_X(), y: p.getState_Y(), layer: 12, rot: 0, shape: p.getState_Pad(), hole: p.getState_Hole?.() ?? null });
}
// Footprint slot regions are fills on the multi layer; the component API does not list
// them, so they are found by a spatial query over the whole board. Each is [left, bottom,
// right, top].
const MULTI_LAYER = 12;
const slots = [];
let cursor;
do {
  const page = await eda.pcb_Primitive.findPrimitives({ bbox: { left: -1000, right: 1000, top: 1000, bottom: -1000 }, layers: [MULTI_LAYER], types: ["Fill"], cursor });
  for (const f of page.items) if (f.type === "Fill" && f.layerId === MULTI_LAYER) slots.push([f.bbox.left, f.bbox.bottom, f.bbox.right, f.bbox.top]);
  cursor = page.hasMore ? page.nextCursor : undefined;
} while (cursor);
const arcs = (await eda.pcb_PrimitiveArc.getAll()).length;
const rat = await eda.pcb_Document.getRatlines();
return { tracks, vias, pads, slots, arcs, ratlines: (rat?.items || []).map(r => ({ net: r.net, startId: r.startId, endId: r.endId, start: r.start, end: r.end })) };
