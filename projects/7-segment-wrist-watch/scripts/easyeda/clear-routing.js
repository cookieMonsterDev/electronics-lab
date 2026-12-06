// Deletes every track, via and pour, so the board can be routed from scratch.
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 1000));
const tracks = (await eda.pcb_PrimitiveLine.getAll()).filter(t => [1, 2, 15, 16].includes(t.getState_Layer()));
const vias = await eda.pcb_PrimitiveVia.getAll();
const pours = await eda.pcb_PrimitivePour.getAll();
const arcs = (await eda.pcb_PrimitiveArc.getAll()).filter(a => [1, 2, 15, 16].includes(a.getState_Layer()));
const id = p => p.getState_PrimitiveId();
if (tracks.length) await eda.pcb_PrimitiveLine.delete(tracks.map(id));
if (vias.length) await eda.pcb_PrimitiveVia.delete(vias.map(id));
if (pours.length) await eda.pcb_PrimitivePour.delete(pours.map(id));
if (arcs.length) await eda.pcb_PrimitiveArc.delete(arcs.map(id));
await eda.pcb_Document.save();
return { tracks: tracks.length, vias: vias.length, pours: pours.length, arcs: arcs.length };
