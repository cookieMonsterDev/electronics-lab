# 7-segment wrist watch

A 42 mm round watch PCB in a retro style. It has four red 7-segment digits with a
colon, a HIGHLIGHTING zone above them for a hand-fitted LED or light bar, and four side
buttons. A LiPo battery charges over USB-C, and the watch is programmed over the same
port.

Designed in EasyEDA Pro for JLCPCB two-layer manufacturing and assembly.

## Specification

| Item          | Value                                                                             |
| ------------- | --------------------------------------------------------------------------------- |
| Board         | Ø 42 mm round, 2 layers, parts on both sides                                      |
| MCU           | STM32L072CZU6, programmed over USB-C with its ROM DFU bootloader                  |
| Display       | 4 × KCSC02-105 0.2 in red digits, multiplexed, plus 2 colon LEDs                  |
| Highlighting  | 2 hand-solder pads for an LED, light bar or filament, switched by the MCU         |
| Inputs        | 4 side-push buttons, reset button on the back                                     |
| Power         | 1S LiPo on a JST SH 2-pin connector, 100 mA USB charging, load sharing, 3.3 V LDO |
| Timekeeping   | 32.768 kHz crystal on the MCU's RTC                                               |
| Case mounting | 4 × M1.6 screw holes with GND rings                                               |

## Board layout

Coordinates are mm from the board centre, +Y towards 12 o'clock.

- **Front:** the four digits across the middle, with the colon between digits 2 and 3.
  - The HIGHLIGHTING box (18 × 5.2 mm) sits above the digits, centred at (0, 11.6).
    Its + and − pads are at its right end, + on top.
  - Four 1.1 mm strap holes outside the box, at (±5, 8.1) and (±5, 15.1), hold the
    light-bar wrapper.
  - The MCU, its crystal and the segment resistors sit below the digits.
- **Edge:**
  - The case screws are on the diagonals at a 17.5 mm radius.
  - The buttons sit in pairs 28° above and below 3 and 9 o'clock, actuators facing
    outward: SW1/SW2 on the left, SW4/SW5 on the right.
  - USB-C opens at 9 o'clock between the left buttons. It is mounted on the back and
    has no through-hole legs, so nothing reaches the display side.
  - The bottom edge is kept free for the strap lugs.
- **Back:** USB protection and the charger, the power path, the LDO, the battery
  connector (right), the reset button, the digit drivers and the highlighting driver.
  The battery can lie flat over them.

## Contents

| Path                                             | What it is                                                                |
| ------------------------------------------------ | ------------------------------------------------------------------------- |
| [`docs/circuit.md`](docs/circuit.md)             | How each block works, the MCU pin map, battery, buttons, bootloader entry |
| [`hardware/bom.csv`](hardware/bom.csv)           | Parts list with LCSC numbers, footprints and board side                   |
| [`hardware/netlist.net`](hardware/netlist.net)   | Schematic netlist (Protel2), checked against the spec                     |
| [`hardware/fabrication/`](hardware/fabrication/) | Files exported from EasyEDA for ordering                                  |
| [`scripts/`](scripts/)                           | The scripts that generated the design, and how to rerun them              |

The EasyEDA project itself stays in EasyEDA Pro.

## Status

Schematic and placement are complete and checked:

- All 212 pins are on their intended nets in the schematic.
- All PCB pads carry the right nets.
- Placement has no overlaps.

Routing, GND pours and DRC: see [Routing result](#routing-result).

### Routing result

To be filled in after autorouting and DRC.

## Before ordering

- [ ] Finish routing so no unrouted connections remain, then get a clean DRC.
- [ ] Check the KCSC02-105 pinout against its datasheet. The design assumes the
      common Kingbright single-digit pinout: A=7, B=6, C=4, D=2, E=1, F=9, G=10,
      cathode on 3 and 8. The datasheet could not be downloaded to confirm it.
- [ ] In the 3D view, confirm the button actuators and the USB-C mouth reach the board
      edge as the case needs.
- [ ] Crystal load capacitors: C10/C11 are 22 pF. The crystal (Epson Q13FC13500004)
      is rated for 12.5 pF load, which usually calls for about 18 pF; 22 pF makes the
      clock run slightly slow.
- [ ] Match the battery's lead polarity to J2 (pin 1 = +) and use at least 100 mAh.
- [ ] Order J3 as "do not place". It is already excluded from the BOM in EasyEDA.
