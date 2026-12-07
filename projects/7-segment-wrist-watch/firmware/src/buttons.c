#include "buttons.h"

struct event_list {
    struct button_event *events;
    int count;
    int capacity;
};

static void add_event(struct event_list *list, enum button button, enum button_action action) {
    if (list->count < list->capacity) {
        list->events[list->count] = (struct button_event){.button = button, .action = action};
        list->count++;
    }
}

static void update_button(struct button_state *state, enum button button, bool is_raw_down,
                          uint32_t now_ms, struct event_list *list) {
    if (is_raw_down != state->is_raw_down) {
        state->is_raw_down = is_raw_down;
        state->raw_since_ms = now_ms;
    }
    bool is_settled = now_ms - state->raw_since_ms >= BUTTON_DEBOUNCE_MS;

    if (is_settled && state->is_raw_down != state->is_down) {
        state->is_down = state->is_raw_down;
        if (state->is_down) {
            state->has_sent_held = false;
            state->down_since_ms = now_ms;
            state->next_repeat_ms = now_ms + BUTTON_REPEAT_DELAY_MS;
            add_event(list, button, BUTTON_PRESSED);
        } else {
            if (!state->has_sent_held) {
                add_event(list, button, BUTTON_SHORT);
            }
            add_event(list, button, BUTTON_RELEASED);
        }
        return;
    }

    if (!state->is_down) {
        return;
    }
    if (!state->has_sent_held && now_ms - state->down_since_ms >= BUTTON_HOLD_MS) {
        state->has_sent_held = true;
        add_event(list, button, BUTTON_HELD);
    }
    // Signed difference, so the comparison survives the millisecond counter wrapping.
    if ((int32_t)(now_ms - state->next_repeat_ms) >= 0) {
        state->next_repeat_ms += BUTTON_REPEAT_MS;
        add_event(list, button, BUTTON_REPEATED);
    }
}

int buttons_update(struct buttons *buttons, uint8_t pressed_mask, uint32_t now_ms,
                   struct button_event *events, int capacity) {
    struct event_list list = {.events = events, .count = 0, .capacity = capacity};
    for (int button = 0; button < BUTTON_COUNT; button++) {
        bool is_raw_down = (pressed_mask & (1u << button)) != 0;
        update_button(&buttons->states[button], (enum button)button, is_raw_down, now_ms, &list);
    }
    return list.count;
}

bool buttons_are_idle(const struct buttons *buttons) {
    for (int button = 0; button < BUTTON_COUNT; button++) {
        const struct button_state *state = &buttons->states[button];
        if (state->is_down || state->is_raw_down) {
            return false;
        }
    }
    return true;
}
