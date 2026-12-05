// Returns what place_labels.py needs: each part's side, rotation and pads (absolute
// position, shape, layer) and its designator text; the free pads (screw and strap holes);
// and the vias. Lengths are in mil.
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 1500));
const parts = {};
for (const c of await eda.pcb_PrimitiveComponent.getAll()) {
  const id = c.getState_PrimitiveId();
  const attrs = await eda.pcb_PrimitiveAttribute.getAll(id);
  const des = attrs.find(a => a.getState_Key() === "Designator");
  const pads = (await eda.pcb_PrimitiveComponent.getAllPinsByPrimitiveId(id)) || [];
  parts[c.getState_Designator()] = {
    layer: c.getState_Layer(),
    x: c.getState_X(), y: c.getState_Y(), rot: c.getState_Rotation(),
    label: des && { id: des.getState_PrimitiveId(), layer: des.getState_Layer(), x: des.getState_X(), y: des.getState_Y(),
      size: des.getState_FontSize(), width: des.getState_LineWidth(), rot: des.getState_Rotation(), visible: des.getState_ValueVisible() },
    pads: pads.map(p => ({ x: p.getState_X(), y: p.getState_Y(), layer: p.getState_Layer(), rot: p.getState_Rotation(), shape: p.getState_Pad(), hole: p.getState_Hole?.() ?? null })),
  };
}
const freePads = (await eda.pcb_PrimitivePad.getAll()).filter(p => /^[HT]\d+$/.test(p.getState_PadNumber()))
  .map(p => ({ x: p.getState_X(), y: p.getState_Y(), shape: p.getState_Pad() }));
const vias = (await eda.pcb_PrimitiveVia.getAll()).map(v => [v.getState_X(), v.getState_Y(), v.getState_Diameter()]);
return { parts, freePads, vias };
