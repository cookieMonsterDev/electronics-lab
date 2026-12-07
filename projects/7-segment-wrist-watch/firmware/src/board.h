#ifndef BOARD_H
#define BOARD_H

// The watch PCB's hardware: display, buttons, highlighting LEDs, RTC and Stop mode.
// Pins follow docs/circuit.md.

#include <stdbool.h>
#include <stdint.h>

#include "watch.h"

// Sets up the pins, the 1 kHz display refresh and the RTC. The RTC keeps its time across
// resets; it starts at 2026-01-01 00:00 after power loss. Returns false when the 32 kHz
// crystal does not start, so the clock cannot run.
bool board_init(void);

// Milliseconds since start-up. It pauses in Stop mode.
uint32_t board_millis(void);

// The buttons held right now, as bits 1 << enum button, before debouncing.
uint8_t board_pressed_buttons(void);

uint64_t board_clock_now(void);
void board_clock_set(uint64_t now);

// Wakes the watch from Stop at the given time. Replaces any earlier alarm.
void board_alarm_set(uint64_t time);
void board_alarm_cancel(void);

void board_show(const struct display_frame *frame);

// Sleeps until the next millisecond tick or button edge.
void board_wait_for_tick(void);

// Turns the display and lights off and enters Stop mode until a button press or the
// alarm. Returns at once when a button is already held.
void board_stop(void);

// The timer default kept in an RTC backup register; 0 when none was saved.
uint32_t board_load_timer_default(void);
void board_save_timer_default(uint32_t seconds);

#endif
