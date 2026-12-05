// Re-links PCB parts to schematic parts by designator. EasyEDA links them by UniqueId, which
// a schematic rebuild renumbers, so run this after a rebuild and before import-to-pcb.js.
await eda.dmt_EditorControl.openDocument("1ae4f5372711f7fa");
await new Promise(r => setTimeout(r, 1000));
const schematicIds = {};
for (const c of await eda.sch_PrimitiveComponent.getAll()) schematicIds[c.getState_Designator()] = c.getState_UniqueId();
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 1500));
const relinked = [];
for (const c of await eda.pcb_PrimitiveComponent.getAll()) {
  const want = schematicIds[c.getState_Designator()];
  if (!want || c.getState_UniqueId() === want) continue;
  c.setState_UniqueId(want);
  await c.done();
  relinked.push(c.getState_Designator());
}
const imported = await eda.pcb_Document.importChanges(undefined, true);
return { relinked, imported };
