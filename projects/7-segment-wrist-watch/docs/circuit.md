# Circuit

How the 7-segment wrist watch works, block by block. Designators match the schematic,
the PCB and [`hardware/bom.csv`](../hardware/bom.csv). The net-level source of truth is
[`scripts/circuit_spec.py`](../scripts/circuit_spec.py).

## Power, charging and battery

```
USB-C VBUS ──┬── U2 MCP73831 charger ── VBAT ── J2 battery (1S LiPo)
             │                            │
             └── D1 Schottky ──┐          Q3 P-MOSFET (on when VBUS is absent)
                               │          │
                               └── VSYS ──┴── U3 XC6206 LDO ── 3V3
```

- **USB input.** J1 is a USB-C receptacle. R1 and R2 (5.1 kΩ on CC1 and CC2) ask the
  charger for default 5 V USB power. U4 (USBLC6-2SC6) protects the data lines.
- **Charging.** U2 (MCP73831) charges a single-cell LiPo to 4.2 V. R3 (10 kΩ on PROG)
  sets the charge current to 100 mA, so use a battery of at least 100 mAh. For a
  different current, use R3 = 1000 V / I_charge.
- **Load sharing.** With USB connected, the watch runs from VBUS through D1, and Q3
  stays off because its gate sits at VBUS. Without USB, R7 and R8 pull VBUS low, Q3
  turns on, and the battery feeds VSYS. The watch's load never flows through the
  charger, so the charger's end-of-charge detection is not confused by it.
- **3.3 V rail.** U3 (XC6206) regulates VSYS to 3.3 V. Below about 3.5 V battery
  voltage the rail follows the battery down; the MCU keeps running to 1.8 V, and the
  LEDs get dimmer.
- **Battery connector.** J2 is a JST SH 2-pin (1.0 mm) on the back. **Pin 1 is
  battery +, pin 2 is GND.** Battery leads are not standardized, so check the polarity
  before plugging in. A flat LiPo fits on the back of the board; the back-side parts
  are low.
- **Monitoring.**
  - Battery voltage: R5/R6 (1 MΩ/1 MΩ) halve VBAT into PA7 (ADC). C12 holds the
    sample.
  - USB present: R7/R8 (100 kΩ/100 kΩ) halve VBUS into PA15.
  - Charge state: the MCP73831 STAT pin reaches PA10 through R4. It is low while
    charging, high when charged, and floating when the charger is off.

## Microcontroller

U1 is an STM32L072CZU6 (Cortex-M0+, 192 KB flash, UFQFPN48). It was chosen because
its ROM bootloader supports USB DFU without an external crystal (ST AN2606, section
70.1), so the watch can be programmed over USB-C with no programmer. The STM32L052
used earlier does not have USB DFU in its bootloader.

| Pin    | Port       | Signal          | Use                                     |
| ------ | ---------- | --------------- | --------------------------------------- |
| 10-16  | PA0-PA6    | MCU_A..MCU_G    | Segments A-G, through R11-R17 (200 Ω)   |
| 17     | PA7        | VBAT_SENSE      | Battery voltage / 2 (ADC)               |
| 18     | PB0        | BTN1            | SW1, active high (also drives BOOT0)    |
| 19     | PB1        | BTN2            | SW2, active low (enable the pull-up)    |
| 20     | PB2        | BTN3            | SW4, active low (enable the pull-up)    |
| 39     | PB3        | BTN4            | SW5, active low (enable the pull-up)    |
| 29     | PA8        | COLON           | Colon LEDs D2/D3 through R18/R19 (1 kΩ) |
| 30     | PA9        | HILITE          | Right highlighting LED (gate of Q4)     |
| 28     | PB15       | HILITE2         | Left highlighting LED (gate of Q5)      |
| 31     | PA10       | CHG_STAT_MCU    | Charger status                          |
| 32, 33 | PA11, PA12 | USB_DM, USB_DP  | USB full speed                          |
| 38     | PA15       | USB_DET         | VBUS / 2                                |
| 40-43  | PB4-PB7    | DIG1-DIG4       | Digit enables (gates of Q1/Q2)          |
| 3, 4   | PC14, PC15 | LSE_IN, LSE_OUT | 32.768 kHz crystal X1 with C10/C11      |
| 7      | NRST       | NRST            | Reset button SW3 and C9                 |
| 44     | BOOT0      | BTN1            | High at reset starts the ROM bootloader |

Power pins: VDD (1, 24, 48), VDDA (9) and VDD_USB (36) go to 3V3, decoupled by C5, C6,
C7, C13 (100 nF) and C8 (1 µF). VSS, VSSA and the exposed pad go to GND.

The RTC crystal X1 (Epson Q13FC13500004, FC-135) is specified for a 12.5 pF load. C10
and C11 are 18 pF C0G: 2 × (12.5 pF − about 3.5 pF of pin and board stray capacitance),
following ST AN2867 (CL = CL1·CL2 / (CL1 + CL2) + Cs).

Spare pins: PC13, PH0, PH1 and PB8-PB14. PA13/PA14 (SWD) are not brought out.

Firmware notes (the firmware itself is in [`../firmware/`](../firmware/)):

- Clock USB from HSI48 and enable the CRS so it trims against USB start-of-frame
  packets; no crystal is needed.
- Enable the internal pull-ups on PB1, PB2 and PB3.
- Keep PA9 and PB15 low until a highlighting LED is wanted. R21 and R23 hold Q4 and Q5
  off during reset.

## Display

- DS1-DS4 are KCSC02-105 single-digit common-cathode displays. Segments A-G of all
  four digits are wired in parallel; pins 3 and 8 are each digit's common cathode.
  The decimal point (pin 5) is not used.
- The digits are multiplexed: drive the segment pins for one digit, then switch that
  digit's cathode to GND with its MOSFET (Q1/Q2, 2N7002DW, gates on PB4-PB7).
- Each segment draws about 7 mA while lit (200 Ω from 3.3 V). At a 1/4 duty cycle the
  average is about 1.7 mA per segment.
- The colon (D2/D3) is driven straight from PA8 at about 1.4 mA per LED.

## Buttons

| Button | Position     | Signal                                           |
| ------ | ------------ | ------------------------------------------------ |
| SW1    | Left, upper  | BTN1 (PB0 and BOOT0), active high, R10 pull-down |
| SW2    | Left, lower  | BTN2 (PB1), active low                           |
| SW4    | Right, upper | BTN3 (PB2), active low                           |
| SW5    | Right, lower | BTN4 (PB3), active low                           |
| SW3    | Back         | Reset                                            |

**Entering the USB bootloader:** hold SW1, press and release SW3 (reset), then release
SW1. The watch appears as "STM32 BOOTLOADER" (DFU) and can be flashed with
STM32CubeProgrammer or `dfu-util`. AN2606 notes that this bootloader version can fail
on some high-speed host controllers; connecting through a USB hub works around it.

Because SW1 also drives BOOT0, holding it during a reset or power-up starts the
bootloader instead of the watch firmware.

## Highlighting outputs

J3 (right end) and J4 (left end) are pairs of 2.54 mm pads inside the HIGHLIGHTING zone,
one per LED, light bar or LED filament soldered on by hand. Both are left out of the
assembly BOM. Each LED has its own resistor, MOSFET and MCU pin, so the firmware can
light either one, both, or alternate them.

| LED   | + pad (upper)       | − pad (lower)         | Switch | MCU pin      |
| ----- | ------------------- | --------------------- | ------ | ------------ |
| Right | J3.1, 3V3 via R20   | J3.2, to GND via Q4   | Q4     | PA9 HILITE   |
| Left  | J4.1, 3V3 via R22   | J4.2, to GND via Q5   | Q5     | PB15 HILITE2 |

- R20 and R22 (100 Ω) set the current: about 13 mA for a red LED, about 3 mA for a blue
  or white one. Use a smaller resistor for blue/white parts, keeping the current within
  the LED rating and the two LEDs together under about 100 mA for the 3V3 regulator.
- Each 2N7002 is rated for about 115 mA continuous, well above one LED's current.
