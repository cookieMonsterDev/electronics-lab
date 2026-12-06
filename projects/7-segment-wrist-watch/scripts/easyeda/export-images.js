// Returns the pictures for the docs as base64 PNGs, for export_images.py:
// - schematic: the schematic page, 4096 px wide.
// - top, bottom: the PCB canvas with only that side's copper, silkscreen and mask shown,
//   seen from the front as the editor draws it.
// - front, back: the 3D preview, looking straight at the top and the bottom side.
//   The API cannot open the preview tab, so open the PCB's 3D preview in EasyEDA once
//   first. It has no camera calls either, so the script clicks the preview's own "Top
//   Side", "Bottom Side" and "Fit All in Window" buttons, found by their titles; if an
//   EasyEDA update renames them, front and back come back empty.
const SCHEMATIC = "1ae4f5372711f7fa";
const PCB = "b8e26d52d00310a6";
const SIDES = { top: [1, 3, 5, 11, 12], bottom: [2, 4, 6, 11, 12] };
const wait = ms => new Promise(r => setTimeout(r, ms));
const base64 = async blob => {
  if (!blob) return null;
  const bytes = new Uint8Array(await blob.arrayBuffer());
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return btoa(binary);
};
const out = {};

await eda.dmt_EditorControl.openDocument(SCHEMATIC);
await wait(1500);
out.schematic = await base64(await eda.sch_ManufactureData.getPngFile("schematic", { width: 4096 }));

await eda.dmt_EditorControl.openDocument(PCB);
await wait(1500);
await eda.pcb_Document.zoomToBoardOutline();
const visible = (await eda.pcb_Layer.getAllLayers()).filter(l => l.layerStatus).map(l => l.id);
for (const [side, layers] of Object.entries(SIDES)) {
  await eda.pcb_Layer.setLayerVisible(layers[0], true); // hides every other layer
  for (const layer of layers.slice(1)) await eda.pcb_Layer.setLayerVisible(layer, false);
  await wait(2000);
  out[side] = await base64(await eda.dmt_EditorControl.getCurrentRenderedAreaImage());
}
for (const layer of visible) await eda.pcb_Layer.setLayerVisible(layer, false);

// The preview tab's ID is the PCB tab's ID with a "2d-" prefix, though it shows the 3D view.
const pcbTab = (await eda.dmt_EditorControl.getSplitScreenTree()).tabs
  .find(t => t.tabId.startsWith(PCB + "@"))?.tabId;
const previewTab = pcbTab && "2d-" + pcbTab;
const previewButton = title => [...document.querySelectorAll("[class*='pcb3d-toolbar-btn']")]
  .find(el => el.getAttribute("title") === title && el.offsetParent !== null);
if (previewTab && await eda.dmt_EditorControl.activateDocument(previewTab)) {
  await wait(1500);
  for (const [name, title] of [["front", "Top Side"], ["back", "Bottom Side"]]) {
    const view = previewButton(title);
    if (!view) continue;
    view.click();
    await wait(2000);
    previewButton("Fit All in Window")?.click();
    await wait(2500);
    out[name] = await base64(await eda.dmt_EditorControl.getCurrentRenderedAreaImage(previewTab));
  }
  await eda.dmt_EditorControl.activateDocument(pcbTab);
}
return out;
