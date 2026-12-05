// Saves the schematic and returns its Protel2 netlist text in `netlist`.
await eda.dmt_EditorControl.openDocument("1ae4f5372711f7fa");
await new Promise(r => setTimeout(r, 800));
await eda.sch_Document.save();
return { netlist: await eda.sch_Netlist.getNetlist("Protel2") };
