// Unit tests for the calendar, the button debouncer and the watch logic. Run: make test

#include <stdio.h>
#include <string.h>

#include "buttons.h"
#include "calendar.h"
#include "watch.h"

static int failure_count;
static int check_count;

#define CHECK(condition)                                                    \
    do {                                                                    \
        check_count++;                                                      \
        if (!(condition)) {                                                 \
            failure_count++;                                                \
            printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #condition);     \
        }                                                                   \
    } while (0)

#define CHECK_TEXT(actual, expected)                                                         \
    do {                                                                                     \
        check_count++;                                                                       \
        if (strcmp((actual), (expected)) != 0) {                                             \
            failure_count++;                                                                 \
            printf("FAIL %s:%d: shows \"%s\", expected \"%s\"\n", __FILE__, __LINE__,       \
                   (actual), (expected));                                                    \
        }                                                                                    \
    } while (0)

static const uint64_t SECOND = TICKS_PER_SECOND;

static uint64_t at(uint16_t year, uint8_t month, uint8_t day, uint8_t hour, uint8_t minute, uint8_t second) {
    struct date_time time = {year, month, day, hour, minute, second};
    return (uint64_t)calendar_to_seconds(&time) * TICKS_PER_SECOND;
}

// The digits as text, with ':' for the colon: "12:34", "0712" or "dAtE".
static const char *shown_text(const struct display_frame *frame) {
    static char text[8];
    static const struct {
        uint8_t segments;
        char letter;
    } glyphs[] = {
        {0x3F, '0'}, {0x06, '1'}, {0x5B, '2'}, {0x4F, '3'}, {0x66, '4'}, {0x6D, '5'},
        {0x7D, '6'}, {0x07, '7'}, {0x7F, '8'}, {0x6F, '9'}, {0x00, ' '}, {0x5E, 'd'},
        {0x77, 'A'}, {0x78, 't'}, {0x79, 'E'}, {0x30, 'I'}, {0x54, 'n'}, {0x50, 'r'},
        {0x39, 'C'}, {0x76, 'H'}, {0x5C, 'o'},
    };
    int length = 0;
    for (int digit = 0; digit < DIGIT_COUNT; digit++) {
        if (digit == 2 && frame->is_colon_on) {
            text[length] = ':';
            length++;
        }
        char letter = '?';
        for (size_t i = 0; i < sizeof glyphs / sizeof glyphs[0]; i++) {
            if (glyphs[i].segments == frame->digits[digit]) {
                letter = glyphs[i].letter;
            }
        }
        text[length] = letter;
        length++;
    }
    text[length] = '\0';
    return text;
}

static const char *render_text(const struct watch *watch, uint64_t now) {
    struct display_frame frame = watch_render(watch, now);
    return shown_text(&frame);
}

static void send(struct watch *watch, enum button button, enum button_action action, uint64_t now) {
    watch_handle_button(watch, (struct button_event){.button = button, .action = action}, now);
}

static void tap(struct watch *watch, enum button button, uint64_t now) {
    send(watch, button, BUTTON_PRESSED, now);
    send(watch, button, BUTTON_SHORT, now);
    send(watch, button, BUTTON_RELEASED, now);
}

static void hold(struct watch *watch, enum button button, uint64_t now) {
    send(watch, button, BUTTON_PRESSED, now);
    send(watch, button, BUTTON_HELD, now);
    send(watch, button, BUTTON_RELEASED, now);
}

static struct watch awake_watch(uint64_t now) {
    struct watch watch;
    watch_init(&watch, TIMER_DEFAULT_SECONDS);
    watch_wake(&watch, now);
    return watch;
}

static void test_calendar(void) {
    CHECK(at(2000, 1, 1, 0, 0, 0) == 0);
    CHECK(calendar_days_in_month(2024, 2) == 29);
    CHECK(calendar_days_in_month(2026, 2) == 28);
    CHECK(calendar_days_in_month(2000, 2) == 29);
    CHECK(calendar_days_in_month(2026, 4) == 30);
    CHECK(calendar_days_in_month(2026, 12) == 31);

    const struct date_time samples[] = {
        {2000, 1, 1, 0, 0, 0}, {2024, 2, 29, 23, 59, 59}, {2024, 3, 1, 0, 0, 0},
        {2026, 12, 7, 8, 30, 15}, {2099, 12, 31, 23, 59, 59},
    };
    for (size_t i = 0; i < sizeof samples / sizeof samples[0]; i++) {
        struct date_time back = calendar_from_seconds(calendar_to_seconds(&samples[i]));
        CHECK(memcmp(&back, &samples[i], sizeof back) == 0);
    }

    CHECK(calendar_weekday(0) == 6);  // 2000-01-01, Saturday
    CHECK(calendar_weekday((uint32_t)(at(2026, 12, 7, 12, 0, 0) / SECOND)) == 1);  // Monday
    CHECK(calendar_weekday((uint32_t)(at(2026, 12, 13, 23, 59, 59) / SECOND)) == 7);  // Sunday
}

#define RECORDED_CAPACITY 64

struct recorded {
    struct button_event events[RECORDED_CAPACITY];
    int count;
};

static void run_buttons(struct buttons *buttons, uint8_t mask, uint32_t from_ms, uint32_t to_ms,
                        struct recorded *recorded) {
    for (uint32_t ms = from_ms; ms < to_ms; ms++) {
        int room = RECORDED_CAPACITY - recorded->count;
        recorded->count += buttons_update(buttons, mask, ms, &recorded->events[recorded->count], room);
    }
}

static int count_actions(const struct recorded *recorded, enum button_action action) {
    int count = 0;
    for (int i = 0; i < recorded->count; i++) {
        if (recorded->events[i].action == action) {
            count++;
        }
    }
    return count;
}

static void test_buttons(void) {
    const uint8_t mode = 1u << BUTTON_MODE;

    struct buttons buttons = {0};
    struct recorded recorded = {0};
    run_buttons(&buttons, mode, 0, 10, &recorded);  // a bounce shorter than the debounce
    run_buttons(&buttons, 0, 10, 100, &recorded);
    CHECK(recorded.count == 0);
    CHECK(buttons_are_idle(&buttons));

    // A short press: PRESSED, then SHORT and RELEASED.
    recorded = (struct recorded){0};
    run_buttons(&buttons, mode, 100, 400, &recorded);
    CHECK(recorded.count == 1 && recorded.events[0].action == BUTTON_PRESSED);
    CHECK(recorded.events[0].button == BUTTON_MODE);
    CHECK(!buttons_are_idle(&buttons));
    run_buttons(&buttons, 0, 400, 500, &recorded);
    CHECK(recorded.count == 3);
    CHECK(recorded.events[1].action == BUTTON_SHORT);
    CHECK(recorded.events[2].action == BUTTON_RELEASED);
    CHECK(buttons_are_idle(&buttons));

    // A long press: HELD once, repeats while held, no SHORT on release.
    recorded = (struct recorded){0};
    run_buttons(&buttons, mode, 1000, 3000, &recorded);
    run_buttons(&buttons, 0, 3000, 3100, &recorded);
    CHECK(count_actions(&recorded, BUTTON_PRESSED) == 1);
    CHECK(count_actions(&recorded, BUTTON_HELD) == 1);
    CHECK(count_actions(&recorded, BUTTON_SHORT) == 0);
    CHECK(count_actions(&recorded, BUTTON_RELEASED) == 1);
    // Pressed at 1020 ms; repeats at 1520, 1640, ... up to 2980 ms.
    CHECK(count_actions(&recorded, BUTTON_REPEATED) == 13);
    CHECK(recorded.events[recorded.count - 1].action == BUTTON_RELEASED);

    // Active-high and active-low mapping is the board's job; here two buttons at once.
    recorded = (struct recorded){0};
    run_buttons(&buttons, (1u << BUTTON_START) | (1u << BUTTON_RESET), 5000, 5100, &recorded);
    CHECK(count_actions(&recorded, BUTTON_PRESSED) == 2);
}

static void test_time_and_sleep(void) {
    uint64_t now = at(2026, 12, 7, 9, 5, 30);
    struct watch watch = awake_watch(now);
    CHECK_TEXT(render_text(&watch, now), " 9:05");
    CHECK_TEXT(render_text(&watch, now + SECOND / 2), " 905");  // the colon blinks

    tap(&watch, BUTTON_START, now);  // seconds view
    CHECK_TEXT(render_text(&watch, now), "05:30");
    tap(&watch, BUTTON_START, now);
    CHECK_TEXT(render_text(&watch, now), " 9:05");

    watch_update(&watch, now + 4 * SECOND);
    CHECK(watch_is_awake(&watch));
    watch_update(&watch, now + 5 * SECOND);
    CHECK(!watch_is_awake(&watch));
    CHECK_TEXT(render_text(&watch, now + 5 * SECOND), "    ");

    // A press while asleep only wakes the display; the rest of that press does nothing.
    now += 60 * SECOND;
    tap(&watch, BUTTON_MODE, now);
    CHECK(watch_is_awake(&watch));
    CHECK(watch.mode == MODE_TIME);
    tap(&watch, BUTTON_MODE, now);
    CHECK(watch.mode == MODE_DATE);
}

static void test_mode_cycle_and_date(void) {
    uint64_t now = at(2026, 12, 7, 23, 59, 0);
    struct watch watch = awake_watch(now);
    tap(&watch, BUTTON_MODE, now);
    CHECK_TEXT(render_text(&watch, now), "dAtE");
    CHECK_TEXT(render_text(&watch, now + SECOND), "0712");
    tap(&watch, BUTTON_START, now + SECOND);
    CHECK_TEXT(render_text(&watch, now + SECOND), "2026");

    tap(&watch, BUTTON_MODE, now);
    CHECK_TEXT(render_text(&watch, now), "tInr");
    CHECK_TEXT(render_text(&watch, now + SECOND), "05:00");
    tap(&watch, BUTTON_MODE, now);
    CHECK_TEXT(render_text(&watch, now), "CHro");
    tap(&watch, BUTTON_MODE, now);
    CHECK(watch.mode == MODE_TIME);
    CHECK_TEXT(render_text(&watch, now), "23:59");
}

static void test_set_time(void) {
    uint64_t now = at(2026, 12, 7, 9, 5, 30) + 100;
    struct watch watch = awake_watch(now);
    hold(&watch, BUTTON_MODE, now);
    CHECK(watch.edit.is_active);
    CHECK_TEXT(render_text(&watch, now), " 9:05");
    // The field being set blinks off late in each second, unless it just changed.
    CHECK_TEXT(render_text(&watch, now - 100 + SECOND * 2 + SECOND * 8 / 10), "  :05");

    for (int i = 0; i < 16; i++) {
        send(&watch, BUTTON_START, BUTTON_PRESSED, now);  // 9 + 16 wraps to 1
    }
    tap(&watch, BUTTON_MODE, now);  // to minutes
    send(&watch, BUTTON_RESET, BUTTON_PRESSED, now);
    send(&watch, BUTTON_RESET, BUTTON_REPEATED, now);
    CHECK_TEXT(render_text(&watch, now), " 1:03");
    tap(&watch, BUTTON_MODE, now);  // saves

    uint64_t clock;
    CHECK(!watch.edit.is_active);
    CHECK(watch_take_new_clock(&watch, &clock));
    CHECK(clock == at(2026, 12, 7, 1, 3, 0));
    CHECK(!watch_take_new_clock(&watch, &clock));
    CHECK_TEXT(render_text(&watch, clock), " 1:03");

    // The light button cancels without saving.
    hold(&watch, BUTTON_MODE, clock);
    send(&watch, BUTTON_START, BUTTON_PRESSED, clock);
    tap(&watch, BUTTON_LIGHT, clock);
    CHECK(!watch.edit.is_active);
    CHECK(!watch_take_new_clock(&watch, &clock));

    // Setting is dropped after 30 s without a press.
    hold(&watch, BUTTON_MODE, clock);
    watch_update(&watch, clock + 29 * SECOND);
    CHECK(watch.edit.is_active);
    watch_update(&watch, clock + 30 * SECOND);
    CHECK(!watch.edit.is_active);
    CHECK(!watch_is_awake(&watch));
}

static void test_set_date(void) {
    uint64_t now = at(2024, 1, 31, 12, 0, 0) + 77;
    struct watch watch = awake_watch(now);
    tap(&watch, BUTTON_MODE, now);
    hold(&watch, BUTTON_MODE, now);
    CHECK_TEXT(render_text(&watch, now), "2024");
    tap(&watch, BUTTON_MODE, now);  // to month
    send(&watch, BUTTON_START, BUTTON_PRESSED, now);
    CHECK_TEXT(render_text(&watch, now), "2902");  // 31 January becomes 29 February
    send(&watch, BUTTON_RESET, BUTTON_PRESSED, now);
    send(&watch, BUTTON_RESET, BUTTON_PRESSED, now);  // back past January to December
    CHECK_TEXT(render_text(&watch, now), "2912");
    tap(&watch, BUTTON_MODE, now);  // to day
    send(&watch, BUTTON_START, BUTTON_PRESSED, now);
    send(&watch, BUTTON_START, BUTTON_PRESSED, now);
    send(&watch, BUTTON_START, BUTTON_PRESSED, now);  // 29, 30, 31, wraps to 1
    CHECK_TEXT(render_text(&watch, now), "0112");
    tap(&watch, BUTTON_MODE, now);

    uint64_t clock;
    CHECK(watch_take_new_clock(&watch, &clock));
    CHECK(clock == at(2024, 12, 1, 12, 0, 0));  // time of day kept, to the whole second
}

static void test_timer(void) {
    uint64_t now = at(2026, 12, 7, 10, 0, 0);
    struct watch watch = awake_watch(now);
    uint64_t alarm;
    tap(&watch, BUTTON_MODE, now);
    tap(&watch, BUTTON_MODE, now);
    CHECK(watch.mode == MODE_TIMER);
    CHECK(!watch_alarm_time(&watch, &alarm));

    tap(&watch, BUTTON_START, now);
    CHECK(watch_alarm_time(&watch, &alarm));
    CHECK(alarm == now + 300 * SECOND);
    CHECK_TEXT(render_text(&watch, now), "05:00");
    CHECK_TEXT(render_text(&watch, now + 1), "05:00");
    CHECK_TEXT(render_text(&watch, now + 61 * SECOND), "03:59");

    // Pause, reset does nothing while running, reset works while paused.
    tap(&watch, BUTTON_RESET, now + 10 * SECOND);
    CHECK(watch.timer.state == TIMER_RUNNING);
    tap(&watch, BUTTON_START, now + 10 * SECOND);
    CHECK(watch.timer.state == TIMER_PAUSED);
    CHECK(!watch_alarm_time(&watch, &alarm));
    CHECK_TEXT(render_text(&watch, now + 100 * SECOND), "04:50");
    tap(&watch, BUTTON_START, now + 100 * SECOND);  // resume: 290 s left
    CHECK(watch_alarm_time(&watch, &alarm));
    CHECK(alarm == now + 390 * SECOND);

    // The display sleeps; the timer keeps going and wakes it when it ends.
    watch_update(&watch, now + 120 * SECOND);
    CHECK(!watch_is_awake(&watch));
    watch_update(&watch, now + 390 * SECOND);
    CHECK(watch_is_awake(&watch));
    CHECK(watch.timer.state == TIMER_RINGING);
    CHECK(!watch_alarm_time(&watch, &alarm));
    struct display_frame frame = watch_render(&watch, now + 390 * SECOND);
    CHECK_TEXT(shown_text(&frame), "00:00");
    CHECK(frame.is_left_light_on != frame.is_right_light_on);

    // Any press stops the ringing; the rest of the press is ignored.
    uint64_t later = now + 395 * SECOND;
    tap(&watch, BUTTON_MODE, later);
    CHECK(watch.timer.state == TIMER_IDLE);
    CHECK(watch.mode == MODE_TIMER);
    CHECK_TEXT(render_text(&watch, later), "05:00");

    // Unanswered ringing stops after 30 s and the display goes off.
    tap(&watch, BUTTON_START, later);
    watch_update(&watch, later + 300 * SECOND);
    CHECK(watch.timer.state == TIMER_RINGING);
    watch_update(&watch, later + 330 * SECOND);
    CHECK(watch.timer.state == TIMER_IDLE);
    CHECK(!watch_is_awake(&watch));
}

static void test_timer_default(void) {
    uint64_t now = at(2026, 12, 7, 10, 0, 0);
    struct watch watch = awake_watch(now);
    watch.mode = MODE_TIMER;
    hold(&watch, BUTTON_MODE, now);
    CHECK_TEXT(render_text(&watch, now), "05:00");
    for (int i = 0; i < 6; i++) {
        send(&watch, BUTTON_RESET, BUTTON_PRESSED, now);  // 5 - 6 wraps to 99
    }
    tap(&watch, BUTTON_MODE, now);
    send(&watch, BUTTON_START, BUTTON_PRESSED, now);
    tap(&watch, BUTTON_MODE, now);
    uint32_t seconds;
    CHECK(watch_take_new_timer_default(&watch, &seconds));
    CHECK(seconds == 99 * 60 + 1);
    CHECK_TEXT(render_text(&watch, now), "99:01");

    // 00:00 is saved as one second.
    hold(&watch, BUTTON_MODE, now);
    send(&watch, BUTTON_START, BUTTON_PRESSED, now);  // 99 wraps to 0
    tap(&watch, BUTTON_MODE, now);
    send(&watch, BUTTON_RESET, BUTTON_PRESSED, now);
    tap(&watch, BUTTON_MODE, now);
    CHECK(watch_take_new_timer_default(&watch, &seconds));
    CHECK(seconds == 1);

    struct watch restored;
    watch_init(&restored, 0);  // nothing saved yet
    CHECK(restored.timer.default_seconds == TIMER_DEFAULT_SECONDS);
    watch_init(&restored, 10 * 60);
    CHECK(restored.timer.default_seconds == 10 * 60);
    watch_init(&restored, TIMER_MAX_SECONDS + 1);
    CHECK(restored.timer.default_seconds == TIMER_DEFAULT_SECONDS);
}

static void test_stopwatch(void) {
    uint64_t now = at(2026, 12, 7, 10, 0, 0);
    struct watch watch = awake_watch(now);
    watch.mode = MODE_STOPWATCH;
    CHECK_TEXT(render_text(&watch, now), "00:00");
    tap(&watch, BUTTON_START, now);
    CHECK_TEXT(render_text(&watch, now + 12 * SECOND + SECOND / 2), "12:50");
    CHECK_TEXT(render_text(&watch, now + 125 * SECOND), "02:05");
    CHECK_TEXT(render_text(&watch, now + (3 * 3600 + 7 * 60) * SECOND), "03:07");
    CHECK_TEXT(render_text(&watch, now + 200ull * 3600 * SECOND), "99:59");

    tap(&watch, BUTTON_RESET, now + 20 * SECOND);  // no reset while running
    tap(&watch, BUTTON_START, now + 20 * SECOND);
    CHECK_TEXT(render_text(&watch, now + 50 * SECOND), "20:00");
    tap(&watch, BUTTON_START, now + 50 * SECOND);  // continues from 20 s
    CHECK_TEXT(render_text(&watch, now + 55 * SECOND), "25:00");

    // Asleep, it keeps counting, and waking returns to it.
    watch_update(&watch, now + 100 * SECOND);
    CHECK(!watch_is_awake(&watch));
    tap(&watch, BUTTON_LIGHT, now + 200 * SECOND);
    CHECK(watch.mode == MODE_STOPWATCH);
    CHECK_TEXT(render_text(&watch, now + 200 * SECOND), "02:50");

    // Setting the clock does not disturb it.
    watch.mode = MODE_TIME;
    hold(&watch, BUTTON_MODE, now + 200 * SECOND);
    send(&watch, BUTTON_START, BUTTON_PRESSED, now + 200 * SECOND);
    tap(&watch, BUTTON_MODE, now + 200 * SECOND);
    tap(&watch, BUTTON_MODE, now + 200 * SECOND);
    uint64_t clock;
    CHECK(watch_take_new_clock(&watch, &clock));
    CHECK(clock == at(2026, 12, 7, 11, 3, 0));
    watch.mode = MODE_STOPWATCH;
    CHECK_TEXT(render_text(&watch, clock), "02:50");

    tap(&watch, BUTTON_START, clock);
    tap(&watch, BUTTON_RESET, clock);
    CHECK_TEXT(render_text(&watch, clock), "00:00");

    // A stopped stopwatch does not bring its mode back on waking.
    watch_update(&watch, clock + 60 * SECOND);
    tap(&watch, BUTTON_LIGHT, clock + 61 * SECOND);
    CHECK(watch.mode == MODE_TIME);
}

static void test_highlighting(void) {
    uint64_t now = at(2026, 12, 7, 10, 0, 0);
    struct watch watch = awake_watch(now);
    struct display_frame frame = watch_render(&watch, now);
    CHECK(!frame.is_left_light_on && !frame.is_right_light_on);

    tap(&watch, BUTTON_LIGHT, now);
    frame = watch_render(&watch, now);
    CHECK(frame.is_left_light_on && frame.is_right_light_on);

    tap(&watch, BUTTON_LIGHT, now);
    frame = watch_render(&watch, now);
    CHECK(frame.is_left_light_on && !frame.is_right_light_on);
    frame = watch_render(&watch, now + SECOND / 2);
    CHECK(!frame.is_left_light_on && frame.is_right_light_on);

    tap(&watch, BUTTON_LIGHT, now);
    CHECK(watch.light == LIGHT_OFF);

    // The light goes off with the display and stays off on the next wake.
    tap(&watch, BUTTON_LIGHT, now);
    watch_update(&watch, now + 5 * SECOND);
    tap(&watch, BUTTON_START, now + 6 * SECOND);
    frame = watch_render(&watch, now + 6 * SECOND);
    CHECK(!frame.is_left_light_on && !frame.is_right_light_on);
}

int main(void) {
    test_calendar();
    test_buttons();
    test_time_and_sleep();
    test_mode_cycle_and_date();
    test_set_time();
    test_set_date();
    test_timer();
    test_timer_default();
    test_stopwatch();
    test_highlighting();
    printf("%d checks, %d failed\n", check_count, failure_count);
    return failure_count == 0 ? 0 : 1;
}
