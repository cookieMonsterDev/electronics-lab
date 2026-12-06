// Switches the PCB to 4 copper layers. Inner 1 holds the GND plane, a solid GND pour that
// easyeda/pour-and-drc.js adds after routing; inner 2 is a signal layer for the autorouter.
// Inner 1 stays a signal-type layer: on a PLANE-type layer EasyEDA created the pour without
// a net. EasyEDA refuses the type change while a pour is on the layer.
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 1000));
const set = await eda.pcb_Layer.setTheNumberOfCopperLayers(4);
await new Promise(r => setTimeout(r, 1000));
await eda.pcb_Layer.modifyLayer(15, { type: "SIGNAL", name: "GND plane" });
const count = await eda.pcb_Layer.getTheNumberOfCopperLayers();
const layers = (await eda.pcb_Layer.getAllLayers()).filter(l => [1, 2, 15, 16].includes(l.id))
  .map(l => ({ id: l.id, name: l.name, type: l.type, status: l.layerStatus }));
await eda.pcb_Document.save();
return { set, count, layers };
