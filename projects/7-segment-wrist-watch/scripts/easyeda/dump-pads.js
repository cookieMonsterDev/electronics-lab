// Returns each PCB part's rotation, footprint and pads (number, dx, dy in mil, net, layer).
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 1500));
const comps = await eda.pcb_PrimitiveComponent.getAll();
const out = {};
for (const c of comps) {
  const des = c.getState_Designator();
  const pads = await eda.pcb_PrimitiveComponent.getAllPinsByPrimitiveId(c.getState_PrimitiveId());
  const cx = c.getState_X(), cy = c.getState_Y();
  out[des] = { rot: c.getState_Rotation(), fp: c.getState_Footprint()?.name, pads: (pads||[]).map(p => [p.getState_PadNumber(), +(p.getState_X()-cx).toFixed(1), +(p.getState_Y()-cy).toFixed(1), p.getState_Net(), p.getState_Layer()]) };
}
return out;
