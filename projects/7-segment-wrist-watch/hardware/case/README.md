# Watch case

A CNC-machined titanium case for the Ø39 mm board, as small as the board allows: a
clawed bezel, the crystal, a mid-case with lugs and a caseback, fastened through the PCB's
four mounting holes. The case holds the board only by the copper rings around those
holes; no other part of the case touches the PCB.

[`case_generator.py`](case_generator.py) builds the case in Autodesk Fusion around the
board's STEP model. [`export_case.py`](export_case.py) writes the STEP files and the
renders below.

| Assembled, front | Assembled, back |
| --- | --- |
| ![Case assembled, front](../../docs/images/case-assembled-front.png) | ![Case assembled, back](../../docs/images/case-assembled-back.png) |

![Case exploded, in assembly order from the caseback up](../../docs/images/case-exploded.png)

## Summary

| Item      | Value |
| --------- | ----- |
| Size      | Ø45 mm, bezel flush with the mid-case, 56 mm lug to lug, 15.2 mm thick (16.3 mm over the screw heads) |
| Strap     | 22 mm. Solid 4 mm lugs, the full height of the mid-case, with Ø1.3 mm through holes and at least 1.1 mm of metal around each |
| Pushers   | Ø5 mm caps at mid-height of the case side, standing 2.0 mm proud, 0.5 mm stroke, with a hard stop on the case |
| USB-C     | Closed port: the case wall has a hole the size of the plug only, and the receptacle's front face closes it from inside |
| Crystal   | Flat Ø41.6 × 1.5 mm with four Ø3.4 mm holes |
| Fasteners | 4 × M1.6 × 6 set screws, 4 × Ø3 × 4 mm M1.6 standoffs and 4 × M1.6 × 5 screws, all on the PCB's holes H1–H4 |
| Edges     | No sharp outside corners. The claws blend into the window with R2 mm, the lugs into the case side with R1 mm |
| Material  | Titanium grade 5 (Ti-6Al-4V) for mid-case, caseback and bezel; see [Size and material](#size-and-material) |
| Mass      | Mid-case 21.2 g, caseback 9.9 g and bezel 4.3 g in titanium. Pushers 4 × 0.44 g and standoffs 4 × 0.19 g in stainless. Glass crystal 4.3 g |

Coordinates below are mm from the board centre, z = 0 on the PCB's back face, as in
[`../3d/7-segment-wrist-watch.step`](../3d/7-segment-wrist-watch.step).

## How it holds together

At each of the PCB's mounting holes H1–H4, a column of parts carries the case:

1. A Ø3 mm boss on the caseback, tapped M1.6, under the hole.
2. An M1.6 × 6 set screw through the hole, 3 mm deep in the boss.
3. A Ø3 × 4 mm M1.6 female-female standoff on the set screw, over the hole. Turning the
   standoff down clamps the board between it and the boss.
4. A Ø3 mm boss under the bezel claw, which passes through the crystal and lands on the
   standoff.
5. An M1.6 × 5 screw through the claw into the top of the standoff.

The boss and the standoff are Ø3.0 mm and the copper ring around each hole is Ø3.2 mm on
both sides, so the clamping force stays on the copper ring. The case bore clears the board
edge by 0.2 mm all round. The mid-case and the crystal never touch the board.

Tightening the four top screws also pulls the bezel down onto the crystal. That clamps
the crystal, a silicone gasket and the mid-case onto the caseback flange. The gasket is
0.3 mm thick free and 0.2 mm when clamped, so it takes up the tolerance between this
stack and the screw columns. The bezel stands 0.2 mm above the mid-case, so it always
lands on the standoffs.

An O-ring on the caseback spigot centres the caseback in the mid-case and keeps it in
place while the watch is turned over during assembly.

### Pushers

The side switches sit on the board 3.4 mm above its back face, near the top of the case
side. To put the buttons in the middle of the side, each pusher is an offset plunger:

- the stem and the Ø5 mm cap are at z = 0.25, the middle of the mid-case side;
- inside the wall, a 3.4 × 0.8 mm block carries the press 3.1 mm up to a Ø2 mm nose on the
  switch axis;
- the block slides in a 3.6 mm pocket, which keeps the plunger from turning, and stops
  against the pocket's outer face, so no clip is needed;
- the cap screws onto the stem's M2 thread from outside.

The plunger moves straight in and out, so the switch sees the same 0.5 mm stroke and hard
stop as before.

### Size and material

The case is Ø45 mm, the smallest the board and the side features allow. The board is
Ø39 mm with 0.2 mm around it, so the full wall is 2.8 mm. The thinnest metal is where the
features cut into that wall:

| Place | Metal left |
| --- | --- |
| Behind each pusher pocket, under the cap's flat seat | 1.0 mm, over a 3.6 mm wide patch |
| Between the groove and the top of the pusher pockets | 0.8 mm at the pocket corners, over 0.4 mm of height |
| Bezel side around the crystal | 1.6 mm |
| Under the USB-C overmould pocket, above the caseback | 0.44 mm, resting on the caseback flange |

The smaller case brings the USB-C overmould pocket closer to the pushers on either side
of it, but 1.8 mm of metal still separates the pocket from their spot faces.

Titanium grade 5 is about three times as strong as 6061 aluminium and stands these thin
spots and knocks well. It weighs 1.6 times as much: about 35 g for mid-case, caseback and
bezel. 7075-T6 aluminium is a lighter and cheaper choice, about 22 g for the same parts.
It is nearly twice as strong as 6061, but it dents more easily than titanium. Below Ø45 mm,
the metal behind the pusher pockets drops under 1 mm, so that is the limit with these
pushers. `case_generator.py` derives the diameter from the board radius and that 1 mm
wall.

### USB-C port

The receptacle's front face stands 0.65 mm outside the bore, so the board cannot go in
past a closed wall. The port is three features, from the outside in:

1. A blind pocket, 12.8 × 6.6 mm, for the cable's overmould.
2. A 0.4 mm wall at the pocket's floor with an 8.6 × 2.8 mm hole, just big enough for the
   plug shell (8.25 × 2.4 mm).
3. Behind the wall, a channel inside the bore, 9.1 mm wide, open at the bottom only. The
   receptacle slides up it during assembly.

The receptacle's front face, 8.94 × 3.16 mm, is larger than the hole and sits 0.1 mm
behind the wall, so it closes the hole from inside. From outside, the only opening is the
receptacle's own mouth; the channel opens into the case only. The cable's overmould
stops on the outside of the wall, so the plug goes in 0.5 mm short of the receptacle
face. Check that with your cables; see the open points.

## Files

| File | Contents |
| --- | --- |
| [`case-assembled.step`](case-assembled.step) | Every case part in place, with the battery and the screws as reference bodies. The PCB is not included; it is in [`../3d/`](../3d/) in the same coordinates |
| [`case-exploded.step`](case-exploded.step) | The same parts pulled apart along the watch axis in assembly order, as in the exploded render |
| [`mid-case.step`](mid-case.step), [`caseback.step`](caseback.step), [`bezel.step`](bezel.step), [`crystal.step`](crystal.step), [`pusher.step`](pusher.step) | One part each, for quotes and machining |
| [`case_generator.py`](case_generator.py) | Fusion script that builds the case |
| [`export_case.py`](export_case.py) | Fusion script that writes the STEP files and the renders |

## Parts

| Part | File | Make it from | Notes |
| --- | --- | --- | --- |
| Mid-case | [`mid-case.step`](mid-case.step) | Titanium grade 5 (Ti-6Al-4V), CNC, bead-blasted or satin; or 7075-T6 aluminium, anodised | Wall, lugs, pusher holes and pockets, and the USB-C port. No features inside reach the board |
| Caseback | [`caseback.step`](caseback.step) | Same | Four Ø3 mm bosses tapped M1.6, a spigot with an O-ring groove, and the reset pin hole |
| Bezel | [`bezel.step`](bezel.step) | Same | 4.5 mm wide ring with a Ø36 mm window and four claws on the diagonals, each with a Ø3 mm boss underneath and a Ø1.8 mm screw hole |
| Crystal | [`crystal.step`](crystal.step) | Laser-cut 1.5 mm PMMA or polycarbonate, or drilled mineral glass | Ø41.6 mm with four Ø3.4 mm holes on the H1–H4 circle, 1.9 mm from the edge; the seat in the bezel is Ø41.8 mm |
| Pusher × 4 | [`pusher.step`](pusher.step) | 316L stainless: plunger milled, cap turned | Plunger (nose, block and stem with an M2 thread) and cap with an M2 blind thread, 1.2 mm deep |
| Standoff × 4 | — | Round Ø3 × 4 mm, M1.6 female-female, stainless or brass | A turned aluminium spacer of the same size works too |
| Set screw × 4 | — | M1.6 × 6, ISO 4026, stainless | Joins boss, board and standoff |
| Screw × 4 | — | M1.6 × 5 slotted cheese head, ISO 1207, stainless | 2.1 mm of thread in the standoff |
| O-ring | — | 37 × 0.8 mm NBR | On the caseback spigot |
| Gasket | — | 0.3 mm silicone sheet, ring Ø41.6 / Ø39.4 mm | Under the crystal |
| Foam pad | — | 0.4 mm double-sided foam tape, 21 × 10.5 mm | Holds the battery on the caseback |

## Machining notes

- **Mid-case.** Turn the ring with the decorative groove (z = 4.3 to 5.0, 0.4 mm deep),
  then mill the lugs and the side features:
  - **Pusher pockets:** four slots inside the bore, 3.6 mm wide and 1.5 mm deep into the
    wall, opening from the bottom up to z = 4.7. They leave 1.2 mm under the crystal and
    1.0 mm of wall behind them.
  - **Pusher holes:** Ø2.1 mm, radial, at z = 0.25 and at 28.25°, 151.75°, 208.25° and
    331.75° from 3 o'clock. Each has a Ø5.6 mm flat spot face 22.2 mm from the centre,
    which the cap stops on.
  - **USB-C port** at 9 o'clock: the 12.8 × 6.6 mm overmould pocket from outside down
    to r = 20.85 (1.65 mm deep), the 8.6 × 2.8 mm plug hole through the 0.4 mm wall, and the 9.1 mm
    channel from the bottom of the bore up to z = 0.0, 0.75 mm deep into the wall.
  - **Spring-bar holes:** Ø1.3 mm, through both lugs, 25.7 mm from the centre.
  - **Rounds:** R1.0 where the lugs meet the case side, R0.6 on the lug edges, R0.5 on
    the top and bottom outer edges and R0.15 in the groove.
- **Caseback.** Turn the plate, the spigot and the O-ring groove (0.6 mm deep, 1.0 mm
  wide). Mill the four Ø3 mm bosses and drill the Ø1.2 mm reset hole at (−4.6, −6.2),
  under SW3. Round the outer edges R0.8 at the bottom and R0.3 at the top.
- **Bezel.** Turn the ring and the crystal seat, then mill the window with the claws.
  The claws blend into the window edge with R2 mm, so a Ø4 mm or smaller end mill cuts
  the whole outline. The window is Ø36 mm, so the lip covers the gasket and 2.8 mm of
  the crystal edge. Round the window edge R0.4, the top outer edge R0.6 and the bottom
  outer edge R0.5.
- **Tapped holes.** Tap the four caseback bosses M1.6, 4.5 mm deep. The model shows them
  at the Ø1.25 mm tap drill. Thread inserts are an option if the set screws will come
  out often.
- **Finish.** Titanium: bead-blast or brush to a satin finish; it needs no coating, and
  anodising it gives colours if wanted. 7075: anodise after machining and chase the
  threads afterwards. Engrave the caseback outside the reset hole, under 0.2 mm deep; it
  is 1.2 mm thick.

## Assembly

The case is splash-resistant at best: the pusher stems run in plain holes and the USB-C
receptacle is open to the outside like any USB-C port. A silicone USB-C dust plug keeps
it clean when no cable is in.

1. **Pushers.** From inside the mid-case, put each plunger's stem out through its hole,
   with the block in its pocket. From outside, screw a cap onto the stem with a drop of
   low-strength threadlocker.
2. **Caseback module.**
   1. Stick the foam pad and the battery onto the caseback.
   2. Screw the four set screws into the bosses, 3 mm deep, with a drop of low-strength
      threadlocker.
   3. Plug the battery into J2. Check the polarity first; see the project README.
   4. Lay the PCB on the bosses, display side up, with the set screws through H1–H4.
   5. Turn the four standoffs onto the set screws until they clamp the board. Stop at
      snug, so the copper rings are pressed but not crushed.
3. **Into the mid-case.**
   1. Fit the O-ring on the caseback spigot.
   2. Lay the mid-case face down on a soft cloth. Pull the four caps outward, so the
      plunger noses clear the board edge.
   3. Lower the caseback module in, display first, with the USB-C receptacle sliding
      into its channel at 9 o'clock, and press the caseback home.
4. **Crystal and bezel.** Turn the watch over. Lay the gasket and the crystal on the
   mid-case, with the crystal's holes over the standoffs. Fit the bezel, its claw bosses
   through the holes.
5. **Screws.** Fit the four M1.6 × 5 screws and tighten them evenly. Stop at snug, about
   0.1 N·m, so the threads in the standoffs and the crystal are not overloaded.

To get to the battery or the board, go backwards. The board comes out still fastened to
the caseback, so it is never handled by its edges. The reset button works through the
pin hole in the caseback without opening the case.

## How it fits the board

| Feature | Clearance |
| --- | --- |
| Board contact | Only the caseback bosses (below) and the standoffs (above), Ø3.0 mm on the Ø3.2 mm copper rings around H1–H4. Their edge stays 0.36 mm inside the rings' Ø3.71 mm copper keep-out |
| Bore | Ø39.4 mm, 0.2 mm around the board; the mid-case is 0.21 mm from the board at its closest |
| Front | 4.4 mm from the PCB to the crystal; the digits are 3.0 mm tall and the side buttons 3.3 mm |
| Back | 5.4 mm from the PCB to the caseback: 0.4 mm foam, 3.8 mm battery and 1.2 mm over the back parts. The caseback spigot stops 0.16 mm under the USB-C shell |
| Pushers | At rest the nose tip is 0.25 mm from the switch and 0.08 mm outside the board edge, and 0.7 mm above the board. A press moves it 0.5 mm: 0.25 mm to the switch plus the switch's 0.25 mm stroke, then the cap lands on its spot face. The switch never takes the full force of a press |
| USB-C | The channel clears the receptacle shell by 0.1 mm at the sides, the top and the front |
| Battery | 21 × 10.5 × 3.8 mm, centred at y = 7.0. It clears Q4 and Q5 by 0.15 mm, Q1 and Q2 by 0.2 mm, U4 by 0.31 mm, J2 by 0.5 mm and the caseback bosses by 0.16 mm |

Run in Fusion against the board's STEP model, the clash check finds no overlap between
any case part, the battery and the PCB parts. The only overlaps are the reference screws
in their tap-drill holes. Only the bosses and the standoffs touch the board; without its
bosses, the caseback stays 0.16 mm from the nearest part, J1.

## Regenerating

1. In Fusion, enable the MCP server or open **Utilities → Scripts and Add-Ins**.
2. Import [`../3d/7-segment-wrist-watch.step`](../3d/7-segment-wrist-watch.step) into a
   new design.
3. Run `case_generator.py`. It groups the board parts into a `PCB` component and hides
   the do-not-place headers J3 and J4. On every run it rebuilds the `Watch case`
   component with all case parts, the battery and the screws.
4. Run `export_case.py`. It writes the part, assembled and exploded STEP files next to
   itself and the three renders to `../../docs/images/`. It hides the layout grid while
   it renders and puts every part back in place at the end. Run through the MCP server,
   where the script has no file path, set `CASE_DIR` to this folder first.

All dimensions are named constants at the top of `case_generator.py`. The ones most
likely to change:

- `FRONT_CLEARANCE`: the light-bar height.
- `STRAP_WIDTH` and `LUG_THICKNESS`.
- `CRYSTAL_THICKNESS`.
- `BATTERY_SIZE` and `BACK_CLEARANCE`: the cell.
- `PUSHER_CAP_RADIUS`: the button size.
- `CLAW_ROOT_ROUND`: how softly the claws blend into the window.

## Open points

- **Light-bar height:** the 4.4 mm front clearance allows a light bar up to about
  3.9 mm tall. Change `FRONT_CLEARANCE` once the part is chosen; the standoff length
  changes with it.
- **Battery to Q4:** 0.15 mm is tight. A thinner foam pad or a cell 0.2 mm thinner
  gives more room.
- **Battery to the bosses:** the two upper bosses leave 0.16 mm at each end of the 21 mm
  cell. The cell is centred between them, and it cannot move down past U4, so only a
  shorter cell gives more room. Pouch cells vary in length, so measure the cell; one up
  to 20.5 mm long gives 0.4 mm.
- **Standoffs:** Ø3 × 4 mm M1.6 standoffs are less common than M2 ones. If none can be
  bought, turn them from aluminium or brass to the size above.
- **DS1:** the board's STEP model has no 3D body for DS1, so the clash check did not
  cover it. It is the same part as DS2–DS4, which all clear.
- **USB-C cables:** the plug stops 0.5 mm short of the receptacle face. If a cable
  charges unreliably, thin the wall (`USB_PORT_WALL`) or open the plug hole.
- **Rattle:** the pushers can rattle by the 0.25 mm rest gap. A Ø2.5 mm wave washer
  under each cap would take it up, but it is not modelled.
- **Material:** the model and the masses use titanium grade 5. To make it in 7075-T6
  aluminium, nothing in the geometry changes; titanium costs more to machine.
