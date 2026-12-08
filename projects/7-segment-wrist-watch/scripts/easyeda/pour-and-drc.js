// Replaces the GND pours on the top, inner 1 (the GND plane) and bottom layers, refills
// them, saves, and runs the detailed DRC.
await eda.dmt_EditorControl.openDocument("952018c47f14b15c");
await new Promise(r => setTimeout(r, 1500));
const old = await eda.pcb_PrimitivePour.getAll();
if (old.length) await eda.pcb_PrimitivePour.delete(old.map(p => p.getState_PrimitiveId()));
const pourRadiusMil = 19.5 / 0.0254 - 12;  // 0.3 mm inside the 39 mm board edge
const POURS = { 1: "GND_TOP", 15: "GND_PLANE", 2: "GND_BOTTOM" };
const made = {};
for (const [layer, name] of Object.entries(POURS)) {
  const poly = eda.pcb_MathPolygon.createPolygon(["CIRCLE", 0, 0, pourRadiusMil]);
  const p = await eda.pcb_PrimitivePour.create("GND", Number(layer), poly, "solid", false, name, 1, 10, false);
  made[name] = !!p;
}
await eda.pcb_PrimitivePour.rebuildAllCopperRegions();
await eda.pcb_Document.save();
const res = await eda.pcb_Drc.checkDetailed({ includeGroups: false });
const violations = res?.violations || [];
return { pours: made, state: res?.state, total: res?.totalCount, failed: res?.failedItems, violations: violations.slice(0, 50) };
