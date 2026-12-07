// Runs the watch logic in a terminal, so the buttons can be tried before the board
// exists. It starts at the computer's local time and lists its keys on screen.
// Run: make sim

#define _DEFAULT_SOURCE  // localtime_r and select under -std=c11 on Linux

#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/select.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#include "calendar.h"
#include "watch.h"

#define FRAME_MICROSECONDS 20000

static struct termios saved_terminal;
static int is_terminal;
static volatile sig_atomic_t was_interrupted;

// Ctrl-C ends the loop normally, so the terminal settings are restored.
static void handle_interrupt(int signal_number) {
    (void)signal_number;
    was_interrupted = 1;
}

static uint64_t computer_now(void) {
    struct timespec spec;
    clock_gettime(CLOCK_REALTIME, &spec);
    struct tm local;
    localtime_r(&spec.tv_sec, &local);
    struct date_time time = {
        .year = (uint16_t)(local.tm_year + 1900),
        .month = (uint8_t)(local.tm_mon + 1),
        .day = (uint8_t)local.tm_mday,
        .hour = (uint8_t)local.tm_hour,
        .minute = (uint8_t)local.tm_min,
        .second = (uint8_t)(local.tm_sec > 59 ? 59 : local.tm_sec),
    };
    uint64_t fraction = (uint64_t)spec.tv_nsec * TICKS_PER_SECOND / 1000000000u;
    return (uint64_t)calendar_to_seconds(&time) * TICKS_PER_SECOND + fraction;
}

static void enter_raw_mode(void) {
    is_terminal = isatty(STDIN_FILENO);
    if (!is_terminal) {
        return;
    }
    tcgetattr(STDIN_FILENO, &saved_terminal);
    struct termios raw = saved_terminal;
    raw.c_lflag &= (tcflag_t)~(ICANON | ECHO);
    tcsetattr(STDIN_FILENO, TCSANOW, &raw);
    printf("\033[2J\033[?25l");  // clear the screen, hide the cursor
}

static void leave_raw_mode(void) {
    if (is_terminal) {
        tcsetattr(STDIN_FILENO, TCSANOW, &saved_terminal);
        printf("\033[?25h\n");
    }
}

// Returns the next key, 0 when none arrived within the frame, or -1 at end of input.
static int read_key(void) {
    fd_set inputs;
    FD_ZERO(&inputs);
    FD_SET(STDIN_FILENO, &inputs);
    struct timeval timeout = {.tv_sec = 0, .tv_usec = FRAME_MICROSECONDS};
    if (select(STDIN_FILENO + 1, &inputs, NULL, NULL, &timeout) <= 0) {
        return 0;
    }
    unsigned char key;
    if (read(STDIN_FILENO, &key, 1) != 1) {
        return -1;
    }
    return key;
}

static void send(struct watch *watch, enum button button, enum button_action action, uint64_t now) {
    watch_handle_button(watch, (struct button_event){.button = button, .action = action}, now);
}

static void press(struct watch *watch, enum button button, bool is_hold, uint64_t now) {
    send(watch, button, BUTTON_PRESSED, now);
    send(watch, button, is_hold ? BUTTON_HELD : BUTTON_SHORT, now);
    send(watch, button, BUTTON_RELEASED, now);
}

static bool handle_key(struct watch *watch, int key, uint64_t now, int64_t *offset) {
    static const char tap_keys[BUTTON_COUNT] = {'l', 'm', 's', 'r'};
    static const char hold_keys[BUTTON_COUNT] = {'L', 'M', 'S', 'R'};
    for (int button = 0; button < BUTTON_COUNT; button++) {
        if (key == tap_keys[button] || key == hold_keys[button]) {
            press(watch, (enum button)button, key == hold_keys[button], now);
        }
    }
    if (key == 'f') {
        *offset += 60 * (int64_t)TICKS_PER_SECOND;
    }
    return key != 'q' && key != -1;
}

static const char *lit_if(uint8_t segments, uint8_t segment, const char *mark) {
    return (segments & segment) ? mark : " ";
}

// Draws the four digits as three text rows, with the colon between the pairs. Each row
// is under 30 characters, well inside its buffer.
static void draw(const struct display_frame *frame, const struct watch *watch) {
    static const char *mode_names[MODE_COUNT] = {"time", "date", "timer", "stopwatch"};
    char rows[3][64] = {"", "", ""};
    for (int digit = 0; digit < DIGIT_COUNT; digit++) {
        uint8_t segments = frame->digits[digit];
        if (digit == 2) {
            const char *dot = frame->is_colon_on ? "o" : " ";
            strcat(rows[0], "   ");
            strcat(rows[1], " ");
            strcat(rows[1], dot);
            strcat(rows[1], " ");
            strcat(rows[2], " ");
            strcat(rows[2], dot);
            strcat(rows[2], " ");
        }
        const char *top[] = {" ", lit_if(segments, SEGMENT_A, "_"), "  "};
        const char *middle[] = {lit_if(segments, SEGMENT_F, "|"), lit_if(segments, SEGMENT_G, "_"),
                                lit_if(segments, SEGMENT_B, "|"), " "};
        const char *bottom[] = {lit_if(segments, SEGMENT_E, "|"), lit_if(segments, SEGMENT_D, "_"),
                                lit_if(segments, SEGMENT_C, "|"), " "};
        for (size_t i = 0; i < 3; i++) {
            strcat(rows[0], top[i]);
        }
        for (size_t i = 0; i < 4; i++) {
            strcat(rows[1], middle[i]);
            strcat(rows[2], bottom[i]);
        }
    }
    printf("\033[H");
    printf("  %s        %s\033[K\n\n", frame->is_left_light_on ? "(*)" : "( )",
           frame->is_right_light_on ? "(*)" : "( )");
    for (int row = 0; row < 3; row++) {
        printf("  %s\033[K\n", rows[row]);
    }
    printf("\n  display %s, %s mode\033[K\n", watch_is_awake(watch) ? "on " : "off",
           mode_names[watch->mode]);
    printf("\n  l m s r: tap SW1 light, SW2 mode, SW4 start/+, SW5 reset/-\033[K\n");
    printf("  L M S R: hold 1.5 s    f: one minute ahead    q: quit\033[K\n");
    fflush(stdout);
}

int main(void) {
    struct watch watch;
    watch_init(&watch, TIMER_DEFAULT_SECONDS);
    int64_t offset = 0;  // the watch's clock minus the computer's, after setting
    watch_wake(&watch, computer_now());
    signal(SIGINT, handle_interrupt);
    enter_raw_mode();

    bool is_running = true;
    while (is_running && !was_interrupted) {
        uint64_t now = computer_now() + (uint64_t)offset;
        int key = read_key();
        if (key != 0) {
            is_running = handle_key(&watch, key, now, &offset);
        }
        uint64_t new_clock;
        if (watch_take_new_clock(&watch, &new_clock)) {
            offset = (int64_t)(new_clock - computer_now());
        }
        uint32_t timer_default;
        watch_take_new_timer_default(&watch, &timer_default);
        now = computer_now() + (uint64_t)offset;
        watch_update(&watch, now);
        struct display_frame frame = watch_render(&watch, now);
        draw(&frame, &watch);
    }
    leave_raw_mode();
    return 0;
}
