# Firmware

Bare-metal C firmware for the watch's STM32L072CZU6. It has five functions:

- show and set the time
- show and set the date
- a countdown timer with an adjustable default (5:00 to start)
- a stopwatch
- the highlighting LEDs

It uses the PCB as designed; the pins are in [`../docs/circuit.md`](../docs/circuit.md).

> Not yet run on a board. The watch logic is covered by unit tests and can be tried in a
> terminal simulator; the hardware layer (`src/board.c`) is checked only by compiling it.
> See [Bring-up](#bring-up).

## Using the watch

The user guide, [`../docs/user-guide.pdf`](../docs/user-guide.pdf), explains every button
and mode. Its source is [`../docs/user-guide/`](../docs/user-guide/); rebuild the PDF
there with `./build-pdf.sh` whenever the behaviour in `src/watch.c` changes.

In short:
- SW1 cycles the highlighting.
- SW2 changes mode: time, date, timer, stopwatch. Holding SW2 sets the current mode's values.
- SW4 starts and stops, or adds one while setting.
- SW5 resets, or subtracts one while setting.

The display is off most of the time: a lit display draws about 30 mA, which would empty a
100 mAh battery in about 3 hours. The first press only wakes it.

SW1 has no hold function on purpose. It also drives BOOT0, so if a reset happened while it
was held, the watch would start the USB bootloader instead of the firmware.

## Building

Needs `arm-none-eabi-gcc` (on macOS: `brew install arm-none-eabi-gcc`), `curl`, `make` and
`shasum`; `make test` and `make sim` also need a host C compiler with the address and
undefined-behaviour sanitizers (`cc`). The first build downloads the ST and ARM CMSIS register headers into `build/`,
pinned to release tags and checked against [`cmsis.sha256`](cmsis.sha256).

```sh
make          # build/watch.bin
make test     # unit tests on this computer, with the address and UB sanitizers
make sim      # try the watch in a terminal
make flash    # flash over USB DFU, see below
```

## Flashing

The STM32's ROM bootloader takes the firmware over USB-C; no programmer is needed. Install
`dfu-util` (`brew install dfu-util`), then:

1. Plug the watch in.
2. Hold SW1, press and release the reset button SW3 on the back, then release SW1. The watch appears as "STM32 BOOTLOADER".
3. Run `make flash`. The watch restarts into the new firmware.

If the bootloader fails to enumerate on a fast USB port, connect through a USB hub (ST
AN2606). Flashing keeps the time: the RTC only resets when the battery and USB are both
removed.

## Simulator

`make sim` runs the same watch logic in a terminal, starting at the computer's local
time. Keys `l m s r` tap SW1, SW2, SW4 and SW5, and the capitals hold them for 1.5 s. `f`
jumps a minute ahead, to reach the end of a timer quickly, and `q` quits.

## Layout

| File                                                    | What it does                                                                |
| ------------------------------------------------------- | --------------------------------------------------------------------------- |
| [`src/watch.c`](src/watch.c), [`src/watch.h`](src/watch.h) | Modes, setting, timer, stopwatch, highlighting and what the display shows; no hardware access |
| [`src/buttons.c`](src/buttons.c)                        | Debouncing, and turning presses into short, hold and repeat events          |
| [`src/calendar.c`](src/calendar.c)                      | Dates to seconds since 2000 and back                                        |
| [`src/board.c`](src/board.c)                            | Pins, display multiplexing, RTC, alarm, Stop mode, settings storage         |
| [`src/main.c`](src/main.c)                              | The main loop that connects the board to the watch logic                    |
| [`src/startup.c`](src/startup.c), [`stm32l072cz.ld`](stm32l072cz.ld) | Vector table, reset handler and memory layout                  |
| [`tests/watch-tests.c`](tests/watch-tests.c)            | Unit tests                                                                  |
| [`sim/watch-sim.c`](sim/watch-sim.c)                    | Terminal simulator                                                          |

How it runs:
- The MCU stays on its 2.1 MHz reset clock.
- While the display is on, SysTick interrupts every millisecond. Each interrupt lights the
  next digit, so each digit is lit a quarter of the time. The main loop sleeps between
  interrupts.
- When the display goes off, the MCU enters Stop mode. A button edge (EXTI lines 0-3) or
  the RTC alarm wakes it; the alarm is set only while the timer runs.
- All times are 1/256 s ticks since 2000. The RTC's subsecond counter provides them, so
  the stopwatch and timer need no running peripheral in Stop.
- The timer default is kept in RTC backup registers, which survive resets but not loss of
  all power.

## Bring-up

Check these on the first board, in order:

1. **Display.** The digit order and segment mapping assume DIG1 is the leftmost digit and
   the Kingbright pinout listed under "Before ordering" in [`../README.md`](../README.md).
   If a digit or segment is swapped, fix `FIRST_DIGIT_PIN` or the segment bits in
   `src/board.c` and `src/watch.h`.
2. **Crystal.** If the crystal does not start within about 2 s, the display shows `Err`
   and the watch sleeps. Check X1 and C10/C11.
3. **Clock accuracy.** C10/C11 are sized for an estimated stray capacitance (see
   [`../docs/circuit.md`](../docs/circuit.md#microcontroller)); a different stray shifts
   the rate by a few ppm. Measure it over a day; the RTC's smooth calibration register
   (`RTC_CALR`) can correct it.
4. **Standby current.** Expect about 5-15 µA in Stop, much of it from the battery
   divider and D1's leakage. More than that means a pin is left floating or driven.
5. **DFU while charging.** The bootloader also listens on USART1 (PA9/PA10), and the
   charger's status output drives PA10. Check that DFU still enumerates with the battery
   charging.

Not done yet:
- A low-battery warning and cut-off using the VBAT_SENSE divider on PA7.
- Showing the charge state (PA10, PA15).
- Using USB in the firmware itself.
