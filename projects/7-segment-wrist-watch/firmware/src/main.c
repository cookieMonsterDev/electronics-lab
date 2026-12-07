#include "board.h"
#include "buttons.h"
#include "watch.h"

#define MAX_BUTTON_EVENTS 8
// Stop is skipped when the timer ends sooner than this. An alarm armed with too little
// margin could match before Stop begins, and the watch would sleep through it.
#define ALARM_MARGIN_TICKS (2u * TICKS_PER_SECOND)
#define CLOCK_ERROR_MS 5000u

struct armed_alarm {
    bool is_armed;
    uint64_t time;
};

static void sync_alarm(const struct watch *watch, struct armed_alarm *alarm) {
    uint64_t time;
    if (!watch_alarm_time(watch, &time)) {
        if (alarm->is_armed) {
            board_alarm_cancel();
            alarm->is_armed = false;
        }
        return;
    }
    if (!alarm->is_armed || alarm->time != time) {
        board_alarm_set(time);
        alarm->is_armed = true;
        alarm->time = time;
    }
}

static bool can_stop(const struct watch *watch, const struct buttons *buttons,
                     const struct armed_alarm *alarm, uint64_t now) {
    if (watch_is_awake(watch) || !buttons_are_idle(buttons) || board_pressed_buttons() != 0) {
        return false;
    }
    return !alarm->is_armed || (int64_t)(alarm->time - now) > (int64_t)ALARM_MARGIN_TICKS;
}

// Shows "Err" for a few seconds, then sleeps. A reset tries to start the crystal again.
static void report_clock_error(void) {
    struct display_frame error = {
        .digits = {SEGMENT_A | SEGMENT_D | SEGMENT_E | SEGMENT_F | SEGMENT_G,
                   SEGMENT_E | SEGMENT_G, SEGMENT_E | SEGMENT_G, 0},
    };
    board_show(&error);
    uint32_t start_ms = board_millis();
    while (board_millis() - start_ms < CLOCK_ERROR_MS) {
        board_wait_for_tick();
    }
    while (true) {
        board_stop();
    }
}

int main(void) {
    if (!board_init()) {
        report_clock_error();
    }

    struct watch watch;
    watch_init(&watch, board_load_timer_default());
    struct buttons buttons = {0};
    struct armed_alarm alarm = {0};
    watch_wake(&watch, board_clock_now());

    while (true) {
        uint64_t now = board_clock_now();
        struct button_event events[MAX_BUTTON_EVENTS];
        int event_count = buttons_update(&buttons, board_pressed_buttons(), board_millis(),
                                         events, MAX_BUTTON_EVENTS);
        for (int i = 0; i < event_count; i++) {
            watch_handle_button(&watch, events[i], now);
        }

        uint64_t new_clock;
        if (watch_take_new_clock(&watch, &new_clock)) {
            board_clock_set(new_clock);
            now = board_clock_now();
        }
        uint32_t timer_default;
        if (watch_take_new_timer_default(&watch, &timer_default)) {
            board_save_timer_default(timer_default);
        }

        watch_update(&watch, now);
        sync_alarm(&watch, &alarm);
        struct display_frame frame = watch_render(&watch, now);
        board_show(&frame);

        if (can_stop(&watch, &buttons, &alarm, now)) {
            board_stop();
        } else {
            board_wait_for_tick();
        }
    }
}
