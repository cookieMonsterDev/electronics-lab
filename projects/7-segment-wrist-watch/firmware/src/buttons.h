#ifndef BUTTONS_H
#define BUTTONS_H

#include <stdbool.h>
#include <stdint.h>

// The side buttons by their role. The bit for each in a pressed mask is 1 << button.
enum button {
    BUTTON_LIGHT,  // SW1, left upper
    BUTTON_MODE,   // SW2, left lower
    BUTTON_START,  // SW4, right upper
    BUTTON_RESET,  // SW5, right lower
    BUTTON_COUNT,
};

enum button_action {
    BUTTON_PRESSED,   // went down
    BUTTON_SHORT,     // released before BUTTON_HELD
    BUTTON_HELD,      // held for BUTTON_HOLD_MS; sent once per press
    BUTTON_REPEATED,  // still held: sent every BUTTON_REPEAT_MS after BUTTON_REPEAT_DELAY_MS
    BUTTON_RELEASED,  // went up; always the last event of a press
};

#define BUTTON_DEBOUNCE_MS 20u
#define BUTTON_HOLD_MS 1500u
#define BUTTON_REPEAT_DELAY_MS 500u
#define BUTTON_REPEAT_MS 120u

struct button_event {
    enum button button;
    enum button_action action;
};

struct button_state {
    bool is_down;          // debounced
    bool is_raw_down;
    bool has_sent_held;
    uint32_t raw_since_ms;
    uint32_t down_since_ms;
    uint32_t next_repeat_ms;
};

struct buttons {
    struct button_state states[BUTTON_COUNT];
};

// Debounces the raw pressed mask sampled at now_ms and writes the resulting events to
// events. Returns how many were written, at most capacity. Call it at least every few ms.
int buttons_update(struct buttons *buttons, uint8_t pressed_mask, uint32_t now_ms,
                   struct button_event *events, int capacity);

// True when every button is up and settled, so nothing is waiting to be debounced.
bool buttons_are_idle(const struct buttons *buttons);

#endif
