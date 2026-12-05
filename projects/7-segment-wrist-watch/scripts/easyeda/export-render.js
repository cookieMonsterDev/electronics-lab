// Returns the ray-traced render of the open 3D view as a PNG in base64, for export_3d.py.
// The API has no camera control: set the view angle in EasyEDA before running this.
await eda.pcb_RayTracerEngine.init();
let blob = null;
// The first frame takes a few seconds; stay under the 30 s bridge timeout.
for (let attempt = 0; attempt < 8 && !blob; attempt++) {
  await new Promise(r => setTimeout(r, 2500));
  blob = await eda.pcb_RayTracerEngine.exportImage();
}
if (!blob) return { png: null };
const bytes = new Uint8Array(await blob.arrayBuffer());
let binary = "";
for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
return { png: btoa(binary) };
