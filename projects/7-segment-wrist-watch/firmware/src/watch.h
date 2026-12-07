#ifndef WATCH_H
#define WATCH_H

// The watch's behaviour: modes, setting, timer, stopwatch and highlighting. It never
// touches hardware. The caller passes the time in ticks and the button events, and gets
// back what to show plus the changes to store; main.c does that on the watch and
// sim/watch-sim.c in a terminal.

#include <stdbool.h>
#include <stdint.h>

#include "buttons.h"

// Times are ticks since 2000-01-01 00:00:00. board.c sets the RTC's synchronous
// prescaler so its subsecond counter counts these.
#define TICKS_PER_SECOND 256u

#define TIMER_DEFAULT_SECONDS (5u * 60u)
#define TIMER_MAX_SECONDS (99u * 60u + 59u)

// Segment bits of a digit, A to G as in the KCSC02-105 datasheet.
#define SEGMENT_A 0x01u
#define SEGMENT_B 0x02u
#define SEGMENT_C 0x04u
#define SEGMENT_D 0x08u
#define SEGMENT_E 0x10u
#define SEGMENT_F 0x20u
#define SEGMENT_G 0x40u

#define DIGIT_COUNT 4

struct display_frame {
    uint8_t digits[DIGIT_COUNT];  // segment bits, left to right
    bool is_colon_on;
    bool is_left_light_on;
    bool is_right_light_on;
};

enum watch_mode {
    MODE_TIME,
    MODE_DATE,
    MODE_TIMER,
    MODE_STOPWATCH,
    MODE_COUNT,
};

enum light_pattern {
    LIGHT_OFF,
    LIGHT_BOTH,
    LIGHT_ALTERNATING,
    LIGHT_PATTERN_COUNT,
};

enum timer_state {
    TIMER_IDLE,     // shows the default duration
    TIMER_RUNNING,
    TIMER_PAUSED,
    TIMER_RINGING,  // reached zero; flashes until a button is pressed or it times out
};

#define EDIT_MAX_FIELDS 3

struct edit {
    bool is_active;
    enum watch_mode mode;  // MODE_TIME, MODE_DATE or MODE_TIMER
    uint8_t field;
    uint8_t field_count;
    uint16_t values[EDIT_MAX_FIELDS];  // hour, minute | year, month, day | minutes, seconds
    uint64_t last_change;
};

struct timer {
    enum timer_state state;
    uint32_t default_seconds;
    uint64_t end;        // while running
    uint64_t remaining;  // while idle or paused
    uint64_t ringing_until;
};

struct stopwatch {
    bool is_running;
    uint64_t start;    // while running
    uint64_t elapsed;  // while stopped
};

struct watch {
    bool is_awake;
    enum watch_mode mode;
    bool shows_detail;  // seconds in time mode, year in date mode
    enum light_pattern light;
    uint8_t ignored_buttons;  // presses that woke the display or stopped the ringing
    uint64_t last_activity;
    uint64_t label_until;
    struct edit edit;
    struct timer timer;
    struct stopwatch stopwatch;
    bool has_new_clock;
    uint64_t new_clock;
    bool has_new_timer_default;
};

// Starts asleep in time mode. A timer default outside 1 s to 99:59 falls back to 5:00.
void watch_init(struct watch *watch, uint32_t timer_default_seconds);

// Turns the display on, in time mode unless the running timer or stopwatch was shown.
void watch_wake(struct watch *watch, uint64_t now);

void watch_handle_button(struct watch *watch, struct button_event event, uint64_t now);

// Ends the timer when it is due and turns the display off after a quiet spell.
void watch_update(struct watch *watch, uint64_t now);

struct display_frame watch_render(const struct watch *watch, uint64_t now);

bool watch_is_awake(const struct watch *watch);

// The time the RTC must wake the watch for, when the timer is running.
bool watch_alarm_time(const struct watch *watch, uint64_t *alarm);

// A new time and date set by the user. Write it to the clock and read the clock again
// before the next watch_update; the stopwatch and timer are already shifted to match.
bool watch_take_new_clock(struct watch *watch, uint64_t *clock);

// A new timer default set by the user, to keep across resets.
bool watch_take_new_timer_default(struct watch *watch, uint32_t *seconds);

#endif
