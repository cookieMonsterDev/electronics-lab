// Writes the board marking on the back silkscreen, like an engraved watch caseback: the
// name curves along the top edge and the author and version along the bottom edge.
// Each letter is its own string, centred on the arc and turned to follow it. Run it again
// to replace an earlier marking. place_labels.py keeps back-side labels inside the ring.
await eda.dmt_EditorControl.openDocument("952018c47f14b15c");
await new Promise(r => setTimeout(r, 1500));

const MIL = 1 / 0.0254;
const BOTTOM_SILKSCREEN = 4;
const ARCS = [
  // Angles are seen from the back, counter-clockwise from 3 o'clock. Letters on the top arc
  // face outward; on the bottom arc they face the centre, so both read left to right.
  { text: "7-SEGMENT WRIST WATCH", angle: 90, outward: true },
  { text: "cookieMonsterDev · v1.0", angle: 270, outward: false },
];
const SIZE = 1.0; // letter height (mm)
const LINE = 0.18; // stroke width (mm)
// Letter centres sit on this circle (mm): the letters' outer edge stays 0.55 mm inside the
// board edge (19.5 mm). The screw-hole pads reach 18.8 mm, but only on the diagonals, beyond
// both arcs.
const RADIUS = 18.35;
const LETTER_GAP = 0.12 * SIZE; // between letters (mm)
const SPACE = 0.5 * SIZE; // width of a space (mm)
// "·" is drawn as a round dot rather than taken from the font, which has no such glyph.
const DOT = "·";
const DOT_WIDTH = 0.5 * SIZE; // room the dot takes on the arc (mm)
const DOT_D = 0.35 * SIZE; // dot diameter (mm)
const RING_INNER = 17.4; // strings beyond this radius (mm) belong to an earlier marking

// Remove the earlier marking: every back-silkscreen string and dot in the outer ring.
const inRing = (x, y) => Math.hypot(x, y) / MIL > RING_INNER;
const old = (await eda.pcb_PrimitiveString.getAll(BOTTOM_SILKSCREEN)).filter(s =>
  inRing(s.getState_X(), s.getState_Y()));
if (old.length) await eda.pcb_PrimitiveString.delete(old.map(s => s.getState_PrimitiveId()));
const oldDots = [];
for (const f of await eda.pcb_PrimitiveFill.getAll(BOTTOM_SILKSCREEN)) {
  const b = await eda.pcb_Primitive.getPrimitivesBBox([f.getState_PrimitiveId()]);
  if (inRing((b.minX + b.maxX) / 2, (b.minY + b.maxY) / 2)) oldDots.push(f.getState_PrimitiveId());
}
if (oldDots.length) await eda.pcb_PrimitiveFill.delete(oldDots);

// Measure each letter's width in the default font. Back-silkscreen text takes mirror=false,
// as EasyEDA's own back-side designators do: it then reads correctly from the back.
const width = { " ": SPACE, [DOT]: DOT_WIDTH };
for (const ch of new Set(ARCS.map(a => a.text).join(""))) {
  if (ch in width) continue;
  const probe = await eda.pcb_PrimitiveString.create(BOTTOM_SILKSCREEN, 0, 0, ch, "default", SIZE * MIL, LINE * MIL, 5, 0, false, 0, false, false);
  const box = await eda.pcb_Primitive.getPrimitivesBBox([probe.getState_PrimitiveId()]);
  width[ch] = (box.maxX - box.minX) / MIL;
  await eda.pcb_PrimitiveString.delete([probe.getState_PrimitiveId()]);
}

const res = { letters: 0, failed: [], spanDegrees: [] };
for (const arc of ARCS) {
  const letters = [...arc.text];
  const total = letters.reduce((sum, ch) => sum + width[ch], 0) + LETTER_GAP * (letters.length - 1);
  const span = total / RADIUS; // radians
  res.spanDegrees.push(Math.round(span * 180 / Math.PI));
  let along = 0;
  for (const ch of letters) {
    const offset = (along + width[ch] / 2) / RADIUS;
    along += width[ch] + LETTER_GAP;
    if (ch === " ") continue;
    const centre = arc.angle * Math.PI / 180;
    const theta = arc.outward ? centre + span / 2 - offset : centre - span / 2 + offset;
    const deg = theta * 180 / Math.PI;
    const turn = arc.outward ? deg - 90 : deg + 90; // letter rotation seen from the back
    // Seen from the top the back is mirrored left to right, so x flips. Back-silkscreen text
    // with rotation r reads at 180 - r seen from the top, which is r seen from the back, so
    // the rotation needs no conversion.
    const x = -RADIUS * Math.cos(theta) * MIL;
    const y = RADIUS * Math.sin(theta) * MIL;
    const rotation = ((turn % 360) + 360) % 360;
    const s = ch === DOT
      ? await eda.pcb_PrimitiveFill.create(BOTTOM_SILKSCREEN, eda.pcb_MathPolygon.createPolygon(["CIRCLE", x, y, DOT_D / 2 * MIL]))
      : await eda.pcb_PrimitiveString.create(BOTTOM_SILKSCREEN, x, y, ch, "default", SIZE * MIL, LINE * MIL, 5, rotation, false, 0, false, false);
    if (s) res.letters++;
    else res.failed.push(ch);
  }
}
await eda.pcb_Document.save();
return res;
