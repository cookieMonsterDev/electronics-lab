// Sets the default track width of the active rule set to 0.152 mm so the autorouter can
// leave the 0.5 mm-pitch MCU pads; the JLCPCB two-layer minimum stays at 0.127 mm.
await eda.dmt_EditorControl.openDocument("b8e26d52d00310a6");
await new Promise(r => setTimeout(r, 800));
const current = await eda.pcb_Drc.getCurrentRuleConfiguration();
const track = current.config.Physics.Track.copperThickness1oz.form.data["1"];
track.defaultValue = 0.152;
const saved = await eda.pcb_Drc.overwriteCurrentRuleConfiguration(current.config);
const check = await eda.pcb_Drc.getCurrentRuleConfiguration();
return { saved, track: check.config.Physics.Track.copperThickness1oz.form.data["1"] };
