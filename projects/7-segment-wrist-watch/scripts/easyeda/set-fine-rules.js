// Sets the finer 4-layer design rules the routing needs around the MCU's 0.5 mm-pitch pins:
// 0.127 mm tracks, 0.45/0.2 mm vias and 0.127 mm spacing between tracks, vias and pads.
// All of these are inside JLCPCB's multilayer capability (EasyEDA's "JLCPCB Capability
// (Multiple Layers Board)" preset allows 0.102 mm tracks and 0.3/0.2 mm vias).
// Returns the rules as set.
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 800));

const TRACK = { min: 0.102, default: 0.127 };
const VIA = { outer: 0.45, hole: 0.2 };
const SPACING = 0.127;
// Safe Spacing rows and columns, in the rule table's order.
const ROW = { track: 0, smdPad: 1, thPad: 2, via: 5 };
// Spacing pairs to set: [row, column], the table being lower-triangular.
const PAIRS = [
  [ROW.track, ROW.track], [ROW.smdPad, ROW.track], [ROW.thPad, ROW.track], [ROW.via, ROW.track],
  [ROW.via, ROW.smdPad], [ROW.via, ROW.thPad], [ROW.via, ROW.via],
];

const config = (await eda.pcb_Drc.getCurrentRuleConfiguration()).config;
const track = config.Physics.Track.copperThickness1oz.form.data["1"];
track.minValue = TRACK.min;
track.defaultValue = TRACK.default;
const via = config.Physics["Via Size"].viaSize.form;
via.viaOuterdiameterMin = VIA.outer;
via.viaOuterdiameterDefault = VIA.outer;
via.viaInnerdiameterMin = VIA.hole;
via.viaInnerdiameterDefault = VIA.hole;
const spacing = config.Spacing["Safe Spacing"].copperThickness1oz.tables["1"].content;
for (const [row, column] of PAIRS) spacing[row][column] = SPACING;

await eda.pcb_Drc.overwriteCurrentRuleConfiguration(config);
await eda.pcb_Document.save();

const check = (await eda.pcb_Drc.getCurrentRuleConfiguration()).config;
return {
  track: check.Physics.Track.copperThickness1oz.form.data["1"],
  via: check.Physics["Via Size"].viaSize.form,
  spacing: PAIRS.map(([row, column]) => check.Spacing["Safe Spacing"].copperThickness1oz.tables["1"].content[row][column]),
};
