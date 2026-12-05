// Pulls schematic changes into the PCB. An existing part keeps its old footprint after a
// part swap, so delete that part on the PCB first and run this again.
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 2000));
const imported = await eda.pcb_Document.importChanges(undefined, true);
return { imported, componentCount: (await eda.pcb_PrimitiveComponent.getAll()).length };
