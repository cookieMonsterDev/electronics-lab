#include "watch.h"

#include "calendar.h"

// How long the display stays on after the last button event, in seconds.
#define CLOCK_AWAKE_SECONDS 5u      // time and date modes
#define COUNTER_AWAKE_SECONDS 15u   // timer and stopwatch modes
#define EDIT_AWAKE_SECONDS 30u      // setting; the change is dropped when it runs out
#define RINGING_SECONDS 30u

#define LABEL_TICKS (TICKS_PER_SECOND / 2u)
// A field being set stays lit this long after a change, so it doesn't blink away
// while + or - is held.
#define EDIT_STEADY_TICKS (TICKS_PER_SECOND / 2u)
#define BLINK_OFF_FROM (TICKS_PER_SECOND * 6u / 10u)  // part of each second a blinking field is off

#define STOPWATCH_MAX_SECONDS (100u * 3600u - 1u)

#define BLANK 0x00u

static const uint8_t DIGIT_GLYPHS[10] = {
    SEGMENT_A | SEGMENT_B | SEGMENT_C | SEGMENT_D | SEGMENT_E | SEGMENT_F,              // 0
    SEGMENT_B | SEGMENT_C,                                                              // 1
    SEGMENT_A | SEGMENT_B | SEGMENT_D | SEGMENT_E | SEGMENT_G,                          // 2
    SEGMENT_A | SEGMENT_B | SEGMENT_C | SEGMENT_D | SEGMENT_G,                          // 3
    SEGMENT_B | SEGMENT_C | SEGMENT_F | SEGMENT_G,                                      // 4
    SEGMENT_A | SEGMENT_C | SEGMENT_D | SEGMENT_F | SEGMENT_G,                          // 5
    SEGMENT_A | SEGMENT_C | SEGMENT_D | SEGMENT_E | SEGMENT_F | SEGMENT_G,              // 6
    SEGMENT_A | SEGMENT_B | SEGMENT_C,                                                  // 7
    SEGMENT_A | SEGMENT_B | SEGMENT_C | SEGMENT_D | SEGMENT_E | SEGMENT_F | SEGMENT_G,  // 8
    SEGMENT_A | SEGMENT_B | SEGMENT_C | SEGMENT_D | SEGMENT_F | SEGMENT_G,              // 9
};

#define GLYPH_SMALL_D (SEGMENT_B | SEGMENT_C | SEGMENT_D | SEGMENT_E | SEGMENT_G)
#define GLYPH_A (SEGMENT_A | SEGMENT_B | SEGMENT_C | SEGMENT_E | SEGMENT_F | SEGMENT_G)
#define GLYPH_SMALL_T (SEGMENT_D | SEGMENT_E | SEGMENT_F | SEGMENT_G)
#define GLYPH_E (SEGMENT_A | SEGMENT_D | SEGMENT_E | SEGMENT_F | SEGMENT_G)
#define GLYPH_I (SEGMENT_E | SEGMENT_F)  // on the left, so it differs from 1
#define GLYPH_SMALL_N (SEGMENT_C | SEGMENT_E | SEGMENT_G)
#define GLYPH_SMALL_R (SEGMENT_E | SEGMENT_G)
#define GLYPH_C (SEGMENT_A | SEGMENT_D | SEGMENT_E | SEGMENT_F)
#define GLYPH_H (SEGMENT_B | SEGMENT_C | SEGMENT_E | SEGMENT_F | SEGMENT_G)
#define GLYPH_SMALL_O (SEGMENT_C | SEGMENT_D | SEGMENT_E | SEGMENT_G)

// Shown briefly when MODE switches to a mode; time mode needs none.
static const uint8_t MODE_LABELS[MODE_COUNT][DIGIT_COUNT] = {
    [MODE_DATE] = {GLYPH_SMALL_D, GLYPH_A, GLYPH_SMALL_T, GLYPH_E},             // dAtE
    [MODE_TIMER] = {GLYPH_SMALL_T, GLYPH_I, GLYPH_SMALL_N, GLYPH_SMALL_R},      // tInr
    [MODE_STOPWATCH] = {GLYPH_C, GLYPH_H, GLYPH_SMALL_R, GLYPH_SMALL_O},        // CHro
};

enum edit_field {
    TIME_FIELD_HOUR = 0,
    TIME_FIELD_MINUTE = 1,
    DATE_FIELD_YEAR = 0,
    DATE_FIELD_MONTH = 1,
    DATE_FIELD_DAY = 2,
    TIMER_FIELD_MINUTES = 0,
    TIMER_FIELD_SECONDS = 1,
};

static uint64_t seconds_to_ticks(uint32_t seconds) {
    return (uint64_t)seconds * TICKS_PER_SECOND;
}

static uint32_t whole_seconds(uint64_t ticks) {
    return (uint32_t)(ticks / TICKS_PER_SECOND);
}

static uint32_t subsecond(uint64_t ticks) {
    return (uint32_t)(ticks % TICKS_PER_SECOND);
}

// Signed difference, so a moment in the future reads as not yet reached.
static bool has_reached(uint64_t now, uint64_t moment) {
    return (int64_t)(now - moment) >= 0;
}

static bool is_mode_running(const struct watch *watch, enum watch_mode mode) {
    if (mode == MODE_TIMER) {
        return watch->timer.state == TIMER_RUNNING;
    }
    if (mode == MODE_STOPWATCH) {
        return watch->stopwatch.is_running;
    }
    return false;
}

static void reset_timer(struct timer *timer) {
    timer->state = TIMER_IDLE;
    timer->remaining = seconds_to_ticks(timer->default_seconds);
}

void watch_init(struct watch *watch, uint32_t timer_default_seconds) {
    *watch = (struct watch){.mode = MODE_TIME, .light = LIGHT_OFF};
    if (timer_default_seconds == 0 || timer_default_seconds > TIMER_MAX_SECONDS) {
        timer_default_seconds = TIMER_DEFAULT_SECONDS;
    }
    watch->timer.default_seconds = timer_default_seconds;
    reset_timer(&watch->timer);
}

void watch_wake(struct watch *watch, uint64_t now) {
    watch->is_awake = true;
    watch->last_activity = now;
    if (!is_mode_running(watch, watch->mode)) {
        watch->mode = MODE_TIME;
    }
}

// Drops what is on show: setting in progress, the detail view and the mode label.
static void clear_view(struct watch *watch) {
    watch->edit.is_active = false;
    watch->shows_detail = false;
    watch->label_until = 0;
}

static void go_to_sleep(struct watch *watch) {
    watch->is_awake = false;
    watch->light = LIGHT_OFF;
    clear_view(watch);
}

bool watch_is_awake(const struct watch *watch) {
    return watch->is_awake;
}

// --- Setting -------------------------------------------------------------------------

static void begin_edit(struct watch *watch, uint64_t now) {
    struct edit *edit = &watch->edit;
    struct date_time time = calendar_from_seconds(whole_seconds(now));
    *edit = (struct edit){.is_active = true, .mode = watch->mode, .last_change = now};
    switch (watch->mode) {
        case MODE_TIME:
            edit->field_count = 2;
            edit->values[TIME_FIELD_HOUR] = time.hour;
            edit->values[TIME_FIELD_MINUTE] = time.minute;
            break;
        case MODE_DATE:
            edit->field_count = 3;
            edit->values[DATE_FIELD_YEAR] = time.year;
            edit->values[DATE_FIELD_MONTH] = time.month;
            edit->values[DATE_FIELD_DAY] = time.day;
            break;
        case MODE_TIMER:
            edit->field_count = 2;
            edit->values[TIMER_FIELD_MINUTES] = (uint16_t)(watch->timer.default_seconds / 60);
            edit->values[TIMER_FIELD_SECONDS] = (uint16_t)(watch->timer.default_seconds % 60);
            break;
        default:
            edit->is_active = false;  // the stopwatch has nothing to set
            break;
    }
}

struct value_range {
    uint16_t min;
    uint16_t max;
};

static struct value_range field_range(const struct edit *edit, uint8_t field) {
    switch (edit->mode) {
        case MODE_TIME:
            if (field == TIME_FIELD_HOUR) {
                return (struct value_range){0, 23};
            }
            return (struct value_range){0, 59};
        case MODE_DATE:
            if (field == DATE_FIELD_YEAR) {
                return (struct value_range){CALENDAR_FIRST_YEAR, CALENDAR_LAST_YEAR};
            }
            if (field == DATE_FIELD_MONTH) {
                return (struct value_range){1, 12};
            }
            return (struct value_range){
                1, calendar_days_in_month(edit->values[DATE_FIELD_YEAR],
                                          (uint8_t)edit->values[DATE_FIELD_MONTH])};
        default:
            if (field == TIMER_FIELD_MINUTES) {
                return (struct value_range){0, 99};
            }
            return (struct value_range){0, 59};
    }
}

// Steps the current field by +1 or -1, wrapping around its range.
static void step_field(struct edit *edit, int step, uint64_t now) {
    struct value_range range = field_range(edit, edit->field);
    uint16_t *value = &edit->values[edit->field];
    if (step > 0) {
        *value = *value >= range.max ? range.min : *value + 1;
    } else {
        *value = *value <= range.min ? range.max : *value - 1;
    }
    if (edit->mode == MODE_DATE) {
        // A shorter month or a non-leap year can leave the day past the month's end.
        struct value_range days = field_range(edit, DATE_FIELD_DAY);
        if (edit->values[DATE_FIELD_DAY] > days.max) {
            edit->values[DATE_FIELD_DAY] = days.max;
        }
    }
    edit->last_change = now;
}

// Moves the clock to new_clock. The running stopwatch and timer move with it, so their
// counts don't jump.
static void change_clock(struct watch *watch, uint64_t new_clock, uint64_t now) {
    uint64_t shift = new_clock - now;  // wraps for a move backwards, which the additions undo
    if (watch->stopwatch.is_running) {
        watch->stopwatch.start += shift;
    }
    if (watch->timer.state == TIMER_RUNNING) {
        watch->timer.end += shift;
    }
    watch->last_activity = new_clock;
    watch->has_new_clock = true;
    watch->new_clock = new_clock;
}

static void save_edit(struct watch *watch, uint64_t now) {
    const struct edit *edit = &watch->edit;
    struct date_time time = calendar_from_seconds(whole_seconds(now));
    switch (edit->mode) {
        case MODE_TIME:
            time.hour = (uint8_t)edit->values[TIME_FIELD_HOUR];
            time.minute = (uint8_t)edit->values[TIME_FIELD_MINUTE];
            time.second = 0;
            change_clock(watch, seconds_to_ticks(calendar_to_seconds(&time)), now);
            break;
        case MODE_DATE:
            // Whole seconds, as the RTC restarts its subsecond count when written.
            time.year = edit->values[DATE_FIELD_YEAR];
            time.month = (uint8_t)edit->values[DATE_FIELD_MONTH];
            time.day = (uint8_t)edit->values[DATE_FIELD_DAY];
            change_clock(watch, seconds_to_ticks(calendar_to_seconds(&time)), now);
            break;
        case MODE_TIMER: {
            uint32_t seconds = edit->values[TIMER_FIELD_MINUTES] * 60u + edit->values[TIMER_FIELD_SECONDS];
            if (seconds == 0) {
                seconds = 1;
            }
            watch->timer.default_seconds = seconds;
            watch->has_new_timer_default = true;
            if (watch->timer.state == TIMER_IDLE) {
                reset_timer(&watch->timer);
            }
            break;
        }
        default:
            break;
    }
    watch->edit.is_active = false;
}

static void handle_edit_button(struct watch *watch, struct button_event event, uint64_t now) {
    struct edit *edit = &watch->edit;
    switch (event.button) {
        case BUTTON_LIGHT:
            if (event.action == BUTTON_PRESSED) {
                edit->is_active = false;  // cancel without saving
            }
            break;
        case BUTTON_MODE:
            if (event.action == BUTTON_SHORT) {
                edit->field++;
                edit->last_change = now;
                if (edit->field == edit->field_count) {
                    save_edit(watch, now);
                }
            }
            break;
        case BUTTON_START:
        case BUTTON_RESET:
            if (event.action == BUTTON_PRESSED || event.action == BUTTON_REPEATED) {
                step_field(edit, event.button == BUTTON_START ? 1 : -1, now);
            }
            break;
        default:
            break;
    }
}

// --- Timer and stopwatch -------------------------------------------------------------

static uint64_t timer_remaining(const struct timer *timer, uint64_t now) {
    if (timer->state != TIMER_RUNNING) {
        return timer->remaining;
    }
    if (has_reached(now, timer->end)) {
        return 0;
    }
    return timer->end - now;
}

static void toggle_timer(struct timer *timer, uint64_t now) {
    if (timer->state == TIMER_RUNNING) {
        timer->remaining = timer_remaining(timer, now);
        timer->state = TIMER_PAUSED;
    } else {
        timer->end = now + timer->remaining;
        timer->state = TIMER_RUNNING;
    }
}

static uint64_t stopwatch_elapsed(const struct stopwatch *stopwatch, uint64_t now) {
    if (stopwatch->is_running) {
        return now - stopwatch->start;
    }
    return stopwatch->elapsed;
}

static void toggle_stopwatch(struct stopwatch *stopwatch, uint64_t now) {
    if (stopwatch->is_running) {
        stopwatch->elapsed = stopwatch_elapsed(stopwatch, now);
        stopwatch->is_running = false;
    } else {
        stopwatch->start = now - stopwatch->elapsed;
        stopwatch->is_running = true;
    }
}

// --- Buttons -------------------------------------------------------------------------

static void handle_start(struct watch *watch, uint64_t now) {
    switch (watch->mode) {
        case MODE_TIME:
        case MODE_DATE:
            watch->shows_detail = !watch->shows_detail;
            break;
        case MODE_TIMER:
            toggle_timer(&watch->timer, now);
            break;
        case MODE_STOPWATCH:
            toggle_stopwatch(&watch->stopwatch, now);
            break;
        default:
            break;
    }
}

static void handle_reset(struct watch *watch) {
    if (watch->mode == MODE_TIMER && watch->timer.state == TIMER_PAUSED) {
        reset_timer(&watch->timer);
    }
    if (watch->mode == MODE_STOPWATCH && !watch->stopwatch.is_running) {
        watch->stopwatch.elapsed = 0;
    }
}

static void handle_mode_button(struct watch *watch, struct button_event event, uint64_t now) {
    if (event.action == BUTTON_SHORT) {
        watch->mode = (enum watch_mode)((watch->mode + 1) % MODE_COUNT);
        watch->shows_detail = false;
        if (watch->mode != MODE_TIME) {
            watch->label_until = now + LABEL_TICKS;
        }
    } else if (event.action == BUTTON_HELD) {
        begin_edit(watch, now);
    }
}

void watch_handle_button(struct watch *watch, struct button_event event, uint64_t now) {
    uint8_t button_bit = (uint8_t)(1u << event.button);
    if (watch->ignored_buttons & button_bit) {
        if (event.action == BUTTON_RELEASED) {
            watch->ignored_buttons &= (uint8_t)~button_bit;
        }
        return;
    }
    if (event.action != BUTTON_PRESSED && !watch->is_awake) {
        return;
    }
    if (event.action == BUTTON_PRESSED && (!watch->is_awake || watch->timer.state == TIMER_RINGING)) {
        // This press only wakes the display or stops the ringing; the rest of it is ignored.
        watch->ignored_buttons |= button_bit;
        if (watch->timer.state == TIMER_RINGING) {
            reset_timer(&watch->timer);
            watch->last_activity = now;
        } else {
            watch_wake(watch, now);
        }
        return;
    }

    watch->last_activity = now;
    if (event.action == BUTTON_PRESSED) {
        watch->label_until = 0;
    }
    if (watch->edit.is_active) {
        handle_edit_button(watch, event, now);
        return;
    }
    switch (event.button) {
        case BUTTON_LIGHT:
            if (event.action == BUTTON_PRESSED) {
                watch->light = (enum light_pattern)((watch->light + 1) % LIGHT_PATTERN_COUNT);
            }
            break;
        case BUTTON_MODE:
            handle_mode_button(watch, event, now);
            break;
        case BUTTON_START:
            if (event.action == BUTTON_PRESSED) {
                handle_start(watch, now);
            }
            break;
        case BUTTON_RESET:
            if (event.action == BUTTON_PRESSED) {
                handle_reset(watch);
            }
            break;
        default:
            break;
    }
}

// --- Time passing --------------------------------------------------------------------

static uint32_t awake_seconds(const struct watch *watch) {
    if (watch->edit.is_active) {
        return EDIT_AWAKE_SECONDS;
    }
    if (watch->mode == MODE_TIMER || watch->mode == MODE_STOPWATCH) {
        return COUNTER_AWAKE_SECONDS;
    }
    return CLOCK_AWAKE_SECONDS;
}

void watch_update(struct watch *watch, uint64_t now) {
    struct timer *timer = &watch->timer;
    if (timer->state == TIMER_RUNNING && has_reached(now, timer->end)) {
        timer->state = TIMER_RINGING;
        timer->ringing_until = now + seconds_to_ticks(RINGING_SECONDS);
        watch->is_awake = true;
        watch->mode = MODE_TIMER;
        clear_view(watch);
        watch->last_activity = now;
    }
    if (timer->state == TIMER_RINGING) {
        if (has_reached(now, timer->ringing_until)) {
            reset_timer(timer);
            go_to_sleep(watch);
        }
        return;
    }
    if (watch->is_awake && has_reached(now, watch->last_activity + seconds_to_ticks(awake_seconds(watch)))) {
        go_to_sleep(watch);
    }
}

bool watch_alarm_time(const struct watch *watch, uint64_t *alarm) {
    if (watch->timer.state != TIMER_RUNNING) {
        return false;
    }
    *alarm = watch->timer.end;
    return true;
}

bool watch_take_new_clock(struct watch *watch, uint64_t *clock) {
    if (!watch->has_new_clock) {
        return false;
    }
    watch->has_new_clock = false;
    *clock = watch->new_clock;
    return true;
}

bool watch_take_new_timer_default(struct watch *watch, uint32_t *seconds) {
    if (!watch->has_new_timer_default) {
        return false;
    }
    watch->has_new_timer_default = false;
    *seconds = watch->timer.default_seconds;
    return true;
}

// --- Display -------------------------------------------------------------------------

// Digit positions of the pairs left and right of the colon.
#define LEFT_PAIR 0
#define RIGHT_PAIR 2

// Writes value as two digits, with a leading zero.
static void show_pair(struct display_frame *frame, int position, uint32_t value) {
    frame->digits[position] = DIGIT_GLYPHS[value / 10 % 10];
    frame->digits[position + 1] = DIGIT_GLYPHS[value % 10];
}

// Hours go on the left without a leading zero, as on a clock: " 9:05".
static void show_hours(struct display_frame *frame, uint32_t hours) {
    show_pair(frame, LEFT_PAIR, hours);
    if (hours < 10) {
        frame->digits[LEFT_PAIR] = BLANK;
    }
}

static void show_year(struct display_frame *frame, uint32_t year) {
    show_pair(frame, LEFT_PAIR, year / 100);
    show_pair(frame, RIGHT_PAIR, year % 100);
}

static void hide_pair(struct display_frame *frame, int position) {
    frame->digits[position] = BLANK;
    frame->digits[position + 1] = BLANK;
}

// The colon blinks on this half, and alternating lights switch sides on it.
static bool is_first_half_second(uint64_t now) {
    return subsecond(now) < TICKS_PER_SECOND / 2;
}

static void render_edit(const struct edit *edit, uint64_t now, struct display_frame *frame) {
    bool is_field_lit = subsecond(now) < BLINK_OFF_FROM || now - edit->last_change < EDIT_STEADY_TICKS;
    if (edit->mode == MODE_DATE) {
        if (edit->field == DATE_FIELD_YEAR) {
            if (is_field_lit) {
                show_year(frame, edit->values[DATE_FIELD_YEAR]);
            }
            return;
        }
        show_pair(frame, LEFT_PAIR, edit->values[DATE_FIELD_DAY]);
        show_pair(frame, RIGHT_PAIR, edit->values[DATE_FIELD_MONTH]);
        if (!is_field_lit) {
            hide_pair(frame, edit->field == DATE_FIELD_DAY ? LEFT_PAIR : RIGHT_PAIR);
        }
        return;
    }
    // Time and timer: field 0 (hours or minutes) left of the colon, field 1 right of it.
    frame->is_colon_on = true;
    if (edit->mode == MODE_TIME) {
        show_hours(frame, edit->values[TIME_FIELD_HOUR]);
    } else {
        show_pair(frame, LEFT_PAIR, edit->values[TIMER_FIELD_MINUTES]);
    }
    show_pair(frame, RIGHT_PAIR, edit->values[1]);
    if (!is_field_lit) {
        hide_pair(frame, edit->field == 0 ? LEFT_PAIR : RIGHT_PAIR);
    }
}

static void render_time(const struct watch *watch, uint64_t now, struct display_frame *frame) {
    struct date_time time = calendar_from_seconds(whole_seconds(now));
    if (watch->shows_detail) {
        frame->is_colon_on = true;
        show_pair(frame, LEFT_PAIR, time.minute);
        show_pair(frame, RIGHT_PAIR, time.second);
        return;
    }
    frame->is_colon_on = is_first_half_second(now);
    show_hours(frame, time.hour);
    show_pair(frame, RIGHT_PAIR, time.minute);
}

static void render_date(const struct watch *watch, uint64_t now, struct display_frame *frame) {
    struct date_time time = calendar_from_seconds(whole_seconds(now));
    if (watch->shows_detail) {
        show_year(frame, time.year);
        return;
    }
    show_pair(frame, LEFT_PAIR, time.day);
    show_pair(frame, RIGHT_PAIR, time.month);
}

static void render_timer(const struct timer *timer, uint64_t now, struct display_frame *frame) {
    // Round up, so the count shows 5:00 when it starts and reaches 0:00 as it ends.
    uint32_t seconds = whole_seconds(timer_remaining(timer, now) + TICKS_PER_SECOND - 1);
    frame->is_colon_on = timer->state != TIMER_RUNNING || is_first_half_second(now);
    show_pair(frame, LEFT_PAIR, seconds / 60);
    show_pair(frame, RIGHT_PAIR, seconds % 60);
}

static void render_stopwatch(const struct stopwatch *stopwatch, uint64_t now, struct display_frame *frame) {
    uint64_t elapsed = stopwatch_elapsed(stopwatch, now);
    uint32_t seconds = whole_seconds(elapsed);
    frame->is_colon_on = true;
    if (seconds < 60) {  // SS:hundredths
        show_pair(frame, LEFT_PAIR, seconds);
        show_pair(frame, RIGHT_PAIR, subsecond(elapsed) * 100 / TICKS_PER_SECOND);
    } else if (seconds < 3600) {  // MM:SS
        show_pair(frame, LEFT_PAIR, seconds / 60);
        show_pair(frame, RIGHT_PAIR, seconds % 60);
    } else {  // HH:MM, held at 99:59
        if (seconds > STOPWATCH_MAX_SECONDS) {
            seconds = STOPWATCH_MAX_SECONDS;
        }
        show_pair(frame, LEFT_PAIR, seconds / 3600);
        show_pair(frame, RIGHT_PAIR, seconds / 60 % 60);
    }
}

static void render_lights(enum light_pattern light, uint64_t now, struct display_frame *frame) {
    bool is_left_turn = is_first_half_second(now);
    frame->is_left_light_on = light == LIGHT_BOTH || (light == LIGHT_ALTERNATING && is_left_turn);
    frame->is_right_light_on = light == LIGHT_BOTH || (light == LIGHT_ALTERNATING && !is_left_turn);
}

static void render_ringing(uint64_t now, struct display_frame *frame) {
    // Four flashes a second, with the two lights taking turns.
    bool is_lit = subsecond(now) % (TICKS_PER_SECOND / 4) < TICKS_PER_SECOND / 8;
    if (is_lit) {
        show_pair(frame, LEFT_PAIR, 0);
        show_pair(frame, RIGHT_PAIR, 0);
        frame->is_colon_on = true;
    }
    frame->is_left_light_on = is_lit;
    frame->is_right_light_on = !is_lit;
}

struct display_frame watch_render(const struct watch *watch, uint64_t now) {
    struct display_frame frame = {0};
    if (!watch->is_awake) {
        return frame;
    }
    if (watch->timer.state == TIMER_RINGING) {
        render_ringing(now, &frame);
        return frame;
    }
    render_lights(watch->light, now, &frame);
    if (watch->edit.is_active) {
        render_edit(&watch->edit, now, &frame);
        return frame;
    }
    if (!has_reached(now, watch->label_until)) {
        for (int i = 0; i < DIGIT_COUNT; i++) {
            frame.digits[i] = MODE_LABELS[watch->mode][i];
        }
        return frame;
    }
    switch (watch->mode) {
        case MODE_TIME:
            render_time(watch, now, &frame);
            break;
        case MODE_DATE:
            render_date(watch, now, &frame);
            break;
        case MODE_TIMER:
            render_timer(&watch->timer, now, &frame);
            break;
        case MODE_STOPWATCH:
            render_stopwatch(&watch->stopwatch, now, &frame);
            break;
        default:
            break;
    }
    return frame;
}
