// Pulls schematic changes into the PCB. An existing part keeps its old footprint after a
// part swap, so delete that part on the PCB first and run this again.
// The PCB is a free PCB (in no EasyEDA board), so the schematic is named explicitly.
const SCHEMATIC = "64bbb9724aa37dfc";
await eda.dmt_EditorControl.openDocument("952018c47f14b15c");
await new Promise(r => setTimeout(r, 2000));
const imported = await eda.pcb_Document.importChanges(SCHEMATIC, true);
return { imported, componentCount: (await eda.pcb_PrimitiveComponent.getAll()).length };
