// Deletes every component and wire on the schematic page so build/place-*.js can rebuild it.
await eda.dmt_EditorControl.openDocument("1ae4f5372711f7fa");
await new Promise(r => setTimeout(r, 800));
const components = await eda.sch_PrimitiveComponent.getAll();
const componentIds = components.filter(c => c.getState_ComponentType() !== "sheet").map(c => c.getState_PrimitiveId());
const wireIds = await eda.sch_PrimitiveWire.getAllPrimitiveId();
if (componentIds.length) await eda.sch_PrimitiveComponent.delete(componentIds);
if (wireIds.length) await eda.sch_PrimitiveWire.delete(wireIds);
return { deletedComponents: componentIds.length, deletedWires: wireIds.length };
