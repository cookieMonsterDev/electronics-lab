// Starts the EasyEDA autorouter on every net except GND, on the top, inner 2 and bottom
// layers, keeping the GND fanout (fanout_gnd.py). Inner 1 stays free for the GND plane.
// The layers go in ascending ID order: given [1, 16, 2] (top to bottom), the router put
// the tracks for bottom-side pads on inner 2.
// Pours are removed first so the router does not treat them as obstacles. Returns { jobId }.
//
// The PCB is saved, closed and reopened first: after parts move, EasyEDA's connectivity
// can go stale, and the router then skips nets it no longer sees.
const tab = await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 1000));
const pours = await eda.pcb_PrimitivePour.getAll();
if (pours.length) await eda.pcb_PrimitivePour.delete(pours.map(p => p.getState_PrimitiveId()));
await eda.pcb_Document.save();
await eda.dmt_EditorControl.closeDocument(tab);
await new Promise(r => setTimeout(r, 1500));
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 5000));
return await eda.pcb_Document.startAutoRouting({
  existingPrimitiveMode: "keep", ignoreNets: ["GND"], layers: [1, 2, 16], cornerStyle: 0, optimization: 0,
});
