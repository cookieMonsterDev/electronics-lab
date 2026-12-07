# 7-segment wrist watch

A 42 mm round watch PCB in a retro style. It has four red 7-segment digits with a
colon, a HIGHLIGHTING zone above them for two hand-fitted LEDs or light bars, and four side
buttons. A LiPo battery charges over USB-C, and the watch is programmed over the same
port.

Designed in EasyEDA Pro for JLCPCB four-layer manufacturing and assembly.

| Front                                                  | Back                                                 |
| ------------------------------------------------------ | ---------------------------------------------------- |
| ![3D view of the front](docs/images/pcb-3d-front.png)  | ![3D view of the back](docs/images/pcb-3d-back.png)  |
| ![PCB top layer](docs/images/pcb-top.png)              | ![PCB bottom layer](docs/images/pcb-bottom.png)      |

The full schematic: [`docs/images/schematic.png`](docs/images/schematic.png).
For the whole watch in a concept case, open [`docs/watch-preview.html`](docs/watch-preview.html) in a
browser: it shows the live time, presses the pushers and takes the case apart step by step.

## Specification

| Item          | Value                                                                             |
| ------------- | --------------------------------------------------------------------------------- |
| Board         | Ø 42 mm round, 4 layers (see [Routing result](#routing-result)), parts on both sides |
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
  - The HIGHLIGHTING box (18 × 5.2 mm) sits above the digits, centred at (0, 11.6).
    It has a pair of + and − pads at each end (J3 right, J4 left), + on top.
  - Four 1.1 mm strap holes outside the box, at (±5, 8.1) and (±5, 15.1), hold the
    light-bar wrapper.
  - The MCU sits below the digits, turned so its segment pins face the row of segment
    resistors above it, its USB pins face USB-C and its crystal pins face the crystal
    on its right.
- **Edge:**
  - The case screws are on the diagonals at a 17.5 mm radius.
  - The buttons sit in pairs 28° above and below 3 and 9 o'clock, actuators facing
    outward: SW1/SW2 on the left, SW4/SW5 on the right.
  - USB-C opens at 9 o'clock between the left buttons. It is mounted on the back and
    has no through-hole legs, so nothing reaches the display side.
  - The bottom edge is kept free for the strap lugs.
- **Back:** USB protection and the charger, the power path, the LDO, the battery
  connector (right), the reset button, the digit drivers and the two highlighting
  drivers.
  The battery can lie flat over them.
  - The back silkscreen carries the marking like an engraved caseback: "7-SEGMENT WRIST
    WATCH" curves along the top edge and "cookieMonsterDev · v1.0" along the bottom edge.

## Contents

| Path                                             | What it is                                                                |
| ------------------------------------------------ | ------------------------------------------------------------------------- |
| [`docs/circuit.md`](docs/circuit.md)             | How each block works, the MCU pin map, battery, buttons, bootloader entry |
| [`docs/images/`](docs/images/)                   | Schematic, PCB top and bottom, and 3D pictures exported from EasyEDA      |
| [`docs/watch-preview.html`](docs/watch-preview.html) | Interactive 3D preview of the watch in a concept case, with step-by-step disassembly; open it in a browser, works offline |
| [`hardware/bom.csv`](hardware/bom.csv)           | Parts list with LCSC numbers, footprints and board side                   |
| [`hardware/netlist.net`](hardware/netlist.net)   | Schematic netlist (Protel2), checked against the spec                     |
| [`hardware/fabrication/`](hardware/fabrication/) | Gerber ZIP, pick-and-place and BOM exported from EasyEDA for ordering     |
| [`hardware/3d/`](hardware/3d/)                   | STEP model of the assembled board                                         |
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
- Result: 782 tracks and 125 vias, no unrouted connections.
- DRC: 16 warnings remain, all inside the side-button footprints (SW1, SW2, SW4, SW5). The
  LCSC footprint places the solder pads 0.075–0.15 mm from the button's own peg holes,
  while the rule asks for 0.15 mm. That is also under JLCPCB's usual minimum between an
  unplated hole and copper (about 0.2 mm), so check the DFM report; it is left as LCSC
  draws it for now.

DS1's pin 1 sits over a peg hole of the USB-C connector J1 on the back, and both parts are
fixed by the case. DS1 therefore uses a project copy of the display footprint
(`…-PIN1-NOTCH`) in which pin 1 is two overlapping pads, an L-shape keeping 0.3 mm from
the hole:

- Its outer end, where the display's pin is soldered, keeps the full 1.1 mm width for
  0.69 mm.
- A 0.46 mm strip runs the pad's full 2.2 mm length.

## Before ordering

- [x] Finish routing so no unrouted connections remain, then get a clean DRC (apart from
      the side-button footprint warnings above).
- [ ] Check the JLCPCB quote and DFM report: four layers, 0.2 mm via holes, the
      side-button pad-to-peg-hole spacing and DS1's notched pin-1 pad.
- [ ] Check the notched DS1 pin-1 pad against the KCSC02-105 datasheet's recommended land
      pattern once the datasheet is available.
- [ ] Check the KCSC02-105 pinout against its datasheet. The design assumes the
      common Kingbright single-digit pinout: A=7, B=6, C=4, D=2, E=1, F=9, G=10,
      cathode on 3 and 8. The datasheet could not be downloaded to confirm it.
- [ ] In the 3D view, confirm the button actuators and the USB-C mouth reach the board
      edge as the case needs.
- [ ] Crystal load capacitors: C10/C11 are 22 pF. The crystal (Epson Q13FC13500004)
      is rated for 12.5 pF load, which usually calls for about 18 pF; 22 pF makes the
      clock run slightly slow.
- [ ] Match the battery's lead polarity to J2 (pin 1 = +) and use at least 100 mAh.
- [ ] Order J3 and J4 as "do not place". They are already excluded from the BOM in
      EasyEDA.
