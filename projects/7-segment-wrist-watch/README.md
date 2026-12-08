# 7-segment wrist watch

A 39 mm round watch PCB in a retro style. It has four red 7-segment digits with a
colon, a HIGHLIGHTING zone above them for two hand-fitted LEDs or light bars, and four side
buttons. A LiPo battery charges over USB-C, and the watch is programmed over the same
port.

Designed in EasyEDA Pro for JLCPCB four-layer manufacturing and assembly.

| Front                                                  | Back                                                 |
| ------------------------------------------------------ | ---------------------------------------------------- |
| ![3D view of the front](docs/images/pcb-3d-front.png)  | ![3D view of the back](docs/images/pcb-3d-back.png)  |
| ![PCB top layer](docs/images/pcb-top.png)              | ![PCB bottom layer](docs/images/pcb-bottom.png)      |

The full schematic: [`docs/images/schematic.png`](docs/images/schematic.png).
The case is in [`hardware/case/`](hardware/case/): CNC titanium, Ø45 mm, with a clawed bezel and
Ø5 mm pushers, fastened through the PCB's mounting holes. Only those holes'
copper rings carry the case; nothing else touches the board.

## Specification

| Item          | Value                                                                             |
| ------------- | --------------------------------------------------------------------------------- |
| Board         | Ø 39 mm round, 4 layers (see [Routing result](#routing-result)), parts on both sides |
| MCU           | STM32L072CZU6, programmed over USB-C with its ROM DFU bootloader                  |
| Display       | 4 × KCSC02-105 0.2 in red digits, multiplexed, plus 2 colon LEDs                  |
| Highlighting  | 2 pad pairs for LEDs, light bars or filaments, each switched by its own MCU pin   |
| Inputs        | 4 side-push buttons, reset button on the back                                     |
| Power         | 1S LiPo on a JST SH 2-pin connector, 100 mA USB charging, load sharing, 3.3 V LDO |
| Timekeeping   | 32.768 kHz crystal on the MCU's RTC                                               |
| Case mounting | 4 × M1.6 screw holes with GND rings                                               |
| Firmware      | Time, date, countdown timer, stopwatch and highlighting; see [`firmware/`](firmware/) and the [user guide](docs/user-guide.pdf) |

## Board layout

Coordinates are mm from the board centre, +Y towards 12 o'clock.

- **Front:** the four digits across the middle, with the colon between digits 2 and 3.
  - The digit row is centred on the horizontal centre line: DS1–DS4 at x = −12.15,
    −4.6, 4.6 and 12.15, y = 0. The colon LEDs D2 and D3 sit at (0, ±2.2).
  - The HIGHLIGHTING box (18 × 5.2 mm) sits above the digits, centred at (0, 11.6).
    It has a pair of + and − pads at each end (J3 right, J4 left), + on top.
  - Four 1.1 mm strap holes outside the box, at (±5, 8.1) and (±5, 15.1), hold the
    light-bar wrapper.
  - The MCU sits below the digits, turned so its segment pins face the row of segment
    resistors above it, its USB pins face USB-C and its crystal pins face the crystal
    on its right.
- **Edge:**
  - The case screws are on the diagonals at a 17.2 mm radius: H1–H4 at (±12.16, ±12.16),
    1.7 mm plated holes in 3.2 mm GND pads that stay 0.7 mm inside the edge.
  - The buttons sit in pairs 28.25° above and below 3 and 9 o'clock, actuators facing
    outward: SW1/SW2 on the left, SW4/SW5 on the right. Their centres are at a 17.35 mm
    radius, (±15.28, ±8.21). That angle is the middle of the narrow range, 28.14–28.38°,
    in which a button clears both its screw pad and the outer digit.
  - USB-C (J1) opens at 9 o'clock between the left buttons, centred at (−15.25, 0). It
    is mounted on the back and has no through-hole legs, so nothing reaches the display
    side.
  - The bottom edge is kept free for the strap lugs.
- **Back:** USB protection and the charger, the power path, the LDO, the battery
  connector (right), the reset button (SW3, at (−4.6, −6.2)), the digit drivers and the
  two highlighting drivers.
  The battery can lie flat over them.
  - The back silkscreen carries the marking like an engraved caseback: "7-SEGMENT WRIST
    WATCH" curves along the top edge and "cookieMonsterDev · v1.0" along the bottom edge.

## Contents

| Path                                             | What it is                                                                |
| ------------------------------------------------ | ------------------------------------------------------------------------- |
| [`docs/circuit.md`](docs/circuit.md)             | How each block works, the MCU pin map, battery, buttons, bootloader entry |
| [`docs/images/`](docs/images/)                   | Schematic, PCB top and bottom, and 3D pictures exported from EasyEDA      |
| [`hardware/bom.csv`](hardware/bom.csv)           | Parts list with LCSC numbers, footprints and board side                   |
| [`hardware/netlist.net`](hardware/netlist.net)   | Schematic netlist (Protel2), checked against the spec                     |
| [`hardware/fabrication/`](hardware/fabrication/) | Gerber ZIP, pick-and-place and BOM exported from EasyEDA for ordering     |
| [`hardware/3d/`](hardware/3d/)                   | STEP model of the assembled board                                         |
| [`hardware/case/`](hardware/case/)               | Titanium case: STEP files per part plus assembled and exploded, the Fusion scripts that build and export it, assembly steps |
| [`docs/user-guide.pdf`](docs/user-guide.pdf)     | User guide: buttons, modes, setting, timer, charging, troubleshooting      |
| [`firmware/`](firmware/)                         | Watch firmware: time, date, timer, stopwatch, highlighting; tests and a simulator |
| [`scripts/`](scripts/)                           | The scripts that generated the design, and how to rerun them              |

The EasyEDA project itself stays in EasyEDA Pro.

## Status

The firmware is written and unit-tested but has not run on a board yet; its
[bring-up list](firmware/README.md#bring-up) says what to check first.

The design is complete and checked:

- All 222 pins are on their intended nets in the schematic.
- All PCB pads carry the right nets, and placement has no overlaps.
- The board is fully routed; the DRC result is below.
- Every part label sits inside its part outline where it fits, so the mounted part hides
  it; small passives carry theirs beside the part.

### Routing result

The board has four copper layers:

| Layer   | Use                                       |
| ------- | ----------------------------------------- |
| Top     | Signals, GND pour                         |
| Inner 1 | GND plane (solid pour)                    |
| Inner 2 | Signals                                   |
| Bottom  | Signals, GND pour                         |

- Two layers left about 20 connections unrouted around the MCU, so the board moved to
  four.
- Routing uses 0.127 mm tracks and spacing and 0.45/0.2 mm vias. That is finer than the
  JLCPCB two-layer defaults but within its multilayer capability. The standard 0.61 mm via
  does not fit in front of the MCU's 0.5 mm-pitch pins.
- Every GND pad reaches the plane through a via next to it, which a few neighbouring
  pads share; the MCU's fine-pitch GND pins join its exposed pad, which has four thermal
  vias.
- Result: 730 tracks and 124 vias, no unrouted connections.
- DRC: 20 items remain, all spacing between a pad and a peg hole:
  - 16 inside the side-button footprints (SW1, SW2, SW4, SW5). The LCSC footprint places
    the solder pads 0.075–0.15 mm from the button's own peg holes, while the rule asks for
    0.15 mm. That is also under JLCPCB's usual minimum between an unplated hole and copper
    (about 0.2 mm), so check the DFM report; it is left as LCSC draws it for now.
  - 4 where the peg holes of the USB-C connector J1, on the back, meet DS1's pads (see
    below).

J1's two Ø0.68 mm peg holes sit at (−14.07, ±2.89), under DS1's inner pins:

- They cut 0.21 mm into the inner ends of pins 2 and 9 (SEG_D and SEG_F). The pads run
  3.02–5.22 mm from the display's centre line and the display's terminals 3.8–5.0 mm,
  so the hole takes only copper inward of the terminal.
- They pass 0.10 mm from pins 1 and 10, while the rule asks for 0.15 mm.

The buttons, J1 and the digit row are all fixed by the case, so this stays for now (see
[Before ordering](#before-ordering)). DS1 uses a project copy of the display footprint
(`…-PIN1-NOTCH`) in which pin 1 is two overlapping pads, an L-shape that keeps the full
1.1 mm width for its outer 0.69 mm and a 0.46 mm strip along its full 2.2 mm length. The
notch was made for a J1 peg hole over pin 1; in this layout it only narrows that pad.

## Before ordering

- [x] Finish routing so no unrouted connections remain, then get a clean DRC (apart from
      the pad-to-peg-hole items above).
- [ ] Decide on J1's peg holes over DS1's pins 2 and 9. They clear the pads only with J1
      at x ≤ −17.3, which puts its mouth 2.9 mm beyond the edge. Alternatively, notch
      pins 2 and 9 in the project footprint the way pin 1 is notched, or accept the cut
      and let JLCPCB trim the copper around the holes.
- [ ] Check the JLCPCB quote and DFM report: four layers, 0.2 mm via holes, the
      side-button pad-to-peg-hole spacing and J1's peg holes in DS1's pins 2 and 9.
  - Checked against JLCPCB's published
    [PCB capabilities](https://jlcpcb.com/capabilities/pcb-capabilities) on 2026-12-07; no
    files uploaded and no quote made:
    - Four layers: standard ("1-32 Layers").
    - 0.45/0.2 mm vias: pass. The multilayer minimum is a 0.15 mm hole and 0.25 mm via;
      0.2–0.25 mm holes cost more only below a 0.45 mm via, so do not shrink the via.
    - 0.127 mm tracks and spacing: pass (multilayer minimum 0.09/0.09 mm).
    - Side-button pads 0.075–0.15 mm from their peg holes: risk. "NPTH to Track" is
      0.2 mm, so expect a DFM flag and copper pulled back from the holes.
    - J1's peg holes in DS1's pins 2 and 9, and 0.10 mm from pins 1 and 10: risk. Expect
      a DFM flag and copper pulled back 0.2 mm from the holes; that trims the pads'
      inner ends, away from the display's terminals.
  - Still to check in the real DFM report: no small-via surcharge, what the engineer does
    with the button pads next to the peg holes (keeping 0.2 mm would trim up to 0.125 mm
    off a pad), and what happens to DS1's pins 1, 2, 9 and 10.
  - Also check the display's part number. The BOM's C698188 is no longer listed at LCSC
    or JLCPCB. Kingbright KCSC02-105 is now
    [C47126931](https://www.lcsc.com/product-detail/C47126931.html), with 15 in stock on
    2026-12-07. Switching the BOM to it is the owner's decision.
- [x] Check the notched DS1 pin-1 pad against the KCSC02-105 datasheet's recommended land
      pattern.
  - [Kingbright KCSC02-105 datasheet, Ver. 12A](https://www.kingbright.com/attachments/file/psearch/000/00/00/KCSC02-105%28Ver.12A%29.pdf):
    body 6.9 × 8 mm, 10 mm across the terminals, 3 mm high. Recommended land: 0.9 × 2.8 mm
    pads at 1.44 mm pitch, 10 mm over the outer ends, so each pad runs 2.2–5.0 mm from
    the centre line; the terminals are 1.2 mm deep (3.8–5.0 mm).
  - The LCSC footprint's 1.1 × 2.2 mm pads run 3.02–5.22 mm: they cover the whole
    terminal and reach 0.22 mm past it.
  - DS1's pin 1 keeps the full 1.1 mm width over 4.53–5.22 mm. Inward of that only the
    0.46 mm strip remains, overlapping the 0.9 mm land width by 0.36 mm. About 63 % of the
    terminal's area is on copper and the outer solder fillet is kept, which is enough
    with nine full pads holding the part.
- [x] Check the KCSC02-105 pinout against its datasheet. The design assumes the
      common Kingbright single-digit pinout: A=7, B=6, C=4, D=2, E=1, F=9, G=10,
      cathode on 3 and 8.
  - Confirmed by the internal circuit diagram in the same datasheet, which also puts DP
    on pin 5 (unused).
- [ ] In the 3D view, confirm the button actuators and the USB-C mouth reach the board
      edge as the case needs.
  - Measured in the STEP model (`hardware/3d/`), from the board centre; the edge is at
    19.5 mm:
    - SW1, SW2, SW4, SW5: the actuator tip sits at 19.33 mm, 0.17 mm inside the edge, with
      the stem's axis about 1.7 mm above the board's top surface. The model matches the
      Alps SKRT drawing: a Ø2 mm stem 0.84 mm proud of the body.
    - J1: the mouth sits at x = −20.35, 0.85 mm beyond the edge at 9 o'clock and about
      1.3 mm beyond it at its corners. Its shell reaches 3.24 mm below the board.
  - Owner decision: the buttons stay where they are, so the case pushers must reach in to
    about 19.3 mm.
- [x] Crystal load capacitors: C10/C11 are 18 pF, set for the crystal's 12.5 pF load.
  - CL 12.5 pF, ESR 70 kΩ: [Epson Q13FC13500004 sheet](https://www.lcsc.com/datasheet/C32346.pdf).
    ST [AN2867](https://www.st.com/resource/en/application_note/an2867-guidelines-for-oscillator-design-on-stm8afals-and-stm32-mcusmpus-stmicroelectronics.pdf)
    lists this crystal for the STM32L0. The calculation is in
    [`docs/circuit.md`](docs/circuit.md#microcontroller).
  - Part: FH 0402CG180J500NT, [C1549](https://www.lcsc.com/product-detail/C1549.html),
    C0G, 0402, 50 V, JLCPCB Basic Part, in the same footprint. Stock on 2026-12-07:
    699,306 at JLCPCB and 89,100 at LCSC.
  - The PCB kept C10/C11's place, rotation, footprint and routing. The netlist and pad
    checks pass, the DRC result above is unchanged, and the fabrication files changed
    only in C10/C11's value and part number.
- [ ] Match the battery's lead polarity to J2 (pin 1 = +) and use at least 100 mAh.
  - Owner decision: no 100 mAh cell fits the case's battery space
    (21 × 10.5 × 3.8 mm). Cells that size hold about 40 mAh:
    - Akyga LP301020: 40 mAh, at most 20.5 × 10.5 × 3.5 mm, protected. Its JST SYP plug
      has to be replaced with a JST SHR-02V-S housing.
    - SparkFun PRT-25270: 40 mAh, protected, already has a JST SH plug, but it is about
      12.7 mm wide.

    A 100 mAh cell is about 31 × 11.5 × 3.8 mm, so it needs a bigger pocket. A 40 mAh
    cell needs R3 of about 25 kΩ, for a 40 mA charge current. R3, `docs/circuit.md`,
    the firmware README and the user guide still assume 100 mAh.
  - Polarity: before plugging in, measure the plug with a meter. Its + wire must go to J2
    pin 1, the VBAT pad. If it is reversed, lift each contact's latch in the housing with
    a needle, pull the wires out and swap them.
- [ ] Order J3 and J4 as "do not place". They are already excluded from the BOM in
      EasyEDA.
  - Checked: "Add into BOM" is off for J3 and J4 in the schematic and on the PCB, and they
    are not in the fabrication BOM. The pick-and-place still lists them as through-hole
    rows (SMD "No"); EasyEDA's export has no option to leave them out.
  - When ordering, JLCPCB flags the BOM and pick-and-place mismatch. Choose "Continue" or
    "Do Not Place" for J3 and J4
    ([JLCPCB help](https://jlcpcb.com/help/article/common-bom-and-cpl-matching-issues-and-explanations)).
