// Deletes tracks and vias that the DRC reports as connected to nothing (leftovers from
// earlier routing runs), repeating until none remain, then reports unrouted connections.
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 1000));
const removed = { tracks: 0, vias: 0 };
for (let pass = 0; pass < 10; pass++) {
  const res = await eda.pcb_Drc.checkDetailed({ includeGroups: false });
  const dangling = (res.violations || []).filter(v => v.errorType === "No Connection");
  const trackIds = dangling.filter(v => v.obj1Type === "Track").map(v => v.obj1);
  const viaIds = dangling.filter(v => v.obj1Type === "Via").map(v => v.obj1);
  if (!trackIds.length && !viaIds.length) break;
  if (trackIds.length) await eda.pcb_PrimitiveLine.delete(trackIds);
  if (viaIds.length) await eda.pcb_PrimitiveVia.delete(viaIds);
  removed.tracks += trackIds.length;
  removed.vias += viaIds.length;
}
const ratlines = await eda.pcb_Document.getRatlines();
return { removed, unrouted: ratlines?.total ?? ratlines?.items?.length, sample: (ratlines?.items || ratlines?.list || []).slice(0, 15) };
