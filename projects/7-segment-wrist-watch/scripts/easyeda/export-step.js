// Returns the assembled board (parts, vias, silkscreen and tracks) as a STEP file in base64,
// for export_3d.py.
await eda.dmt_EditorControl.openDocument("952018c47f14b15c");
await new Promise(r => setTimeout(r, 1500));
const file = await eda.pcb_ManufactureData.get3DFile(
  "7-segment-wrist-watch",
  "step",
  ["Component Model", "Via", "Silkscreen", "Wire In Signal Layer"],
  "Outfit",
  true,
);
if (!file) return null;
const bytes = new Uint8Array(await file.arrayBuffer());
let binary = "";
for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
return { name: file.name, base64: btoa(binary) };
