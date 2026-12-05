// Starts the EasyEDA autorouter on the PCB, replacing existing tracks. Returns { jobId }.
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 1500));
await eda.pcb_Document.save();
return await eda.pcb_Document.startAutoRouting({ existingPrimitiveMode: "remove", cornerStyle: 0, optimization: 0 });
