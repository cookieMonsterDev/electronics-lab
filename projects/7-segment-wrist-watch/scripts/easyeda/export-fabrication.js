// Returns the Gerber ZIP, pick-and-place CSV and BOM CSV as base64, for export_fabrication.py.
await eda.dmt_EditorControl.openDocument("952018c47f14b15c");
await new Promise(r => setTimeout(r, 1500));
async function toBase64(file) {
  if (!file) return null;
  const bytes = new Uint8Array(await file.arrayBuffer());
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
  return { name: file.name, base64: btoa(binary) };
}
return {
  gerber: await toBase64(await eda.pcb_ManufactureData.getGerberFile("7-segment-wrist-watch-gerber")),
  pickAndPlace: await toBase64(await eda.pcb_ManufactureData.getPickAndPlaceFile("7-segment-wrist-watch-pick-and-place", "csv")),
  bom: await toBase64(await eda.pcb_ManufactureData.getBomFile("7-segment-wrist-watch-bom", "csv")),
};
