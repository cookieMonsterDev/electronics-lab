#include "board.h"

#include "calendar.h"
#include "stm32l072xx.h"

// The MSI oscillator's frequency after reset; the firmware keeps it.
#define CORE_CLOCK_HZ 2097152u

// PA0-PA6 drive segments A-G through R11-R17.
#define SEGMENT_PINS 0x007Fu
#define COLON_PIN 8u           // PA8, D2/D3
#define RIGHT_LIGHT_PIN 9u     // PA9 HILITE, gate of Q4
#define LEFT_LIGHT_PIN 15u     // PB15 HILITE2, gate of Q5
#define FIRST_DIGIT_PIN 4u     // PB4-PB7 DIG1-DIG4, left to right, gates of Q1/Q2
#define DIGIT_PINS (0xFu << FIRST_DIGIT_PIN)

// PB0-PB3 carry BTN1-BTN4. BTN1 (SW1) is active high with the external pull-down R10,
// because it also drives BOOT0; the others are active low with internal pull-ups.
#define LIGHT_BUTTON_PIN 0u  // PB0 BTN1, SW1
#define MODE_BUTTON_PIN 1u   // PB1 BTN2, SW2
#define START_BUTTON_PIN 2u  // PB2 BTN3, SW4
#define RESET_BUTTON_PIN 3u  // PB3 BTN4, SW5
#define BUTTON_PINS 0xFu
#define ACTIVE_LOW_BUTTON_PINS (BUTTON_PINS & ~(1u << LIGHT_BUTTON_PIN))
#define PORT_B_EXTI_SOURCE 1u

#define GPIO_MODE_INPUT 0u
#define GPIO_MODE_OUTPUT 1u
#define GPIO_PULL_UP 1u

// LSE 32768 Hz / (127 + 1) / (255 + 1) = 1 Hz, with the subsecond counter counting
// TICKS_PER_SECOND.
#define RTC_ASYNC_PREDIV 127u
#define RTC_SYNC_PREDIV (TICKS_PER_SECOND - 1u)
#define RTC_UNLOCK_KEY_1 0xCAu
#define RTC_UNLOCK_KEY_2 0x53u
#define RTC_LOCK_KEY 0xFFu
// Compare all 8 subsecond bits, so the alarm fires at the tick rather than the second.
#define RTC_ALARM_SUBSECOND_BITS 8u
// Roughly 2 s at the start-up clock. The crystal can take about a second to start.
#define LSE_START_ATTEMPTS 1000000u
#define INITIAL_YEAR 2026

// RTC backup registers survive resets and are cleared with the RTC on power loss.
#define CLOCK_SET_MAGIC 0xC10C0001u  // BKP2R: the calendar has been written
#define SETTINGS_MAGIC 0x57A7C401u   // BKP0R: BKP1R holds the timer default

static volatile uint32_t millis;
static volatile uint8_t shown_digits[DIGIT_COUNT];
static uint8_t refreshed_digit;

// Sets the 2-bit field of every pin in pins to value, in MODER or PUPDR.
static void set_pin_fields(volatile uint32_t *reg, uint32_t pins, uint32_t value) {
    for (uint32_t pin = 0; pin < 16; pin++) {
        if (pins & (1u << pin)) {
            *reg = (*reg & ~(3u << (pin * 2))) | (value << (pin * 2));
        }
    }
}

static void write_pin(GPIO_TypeDef *port, uint32_t pin, bool is_high) {
    if (is_high) {
        port->BSRR = 1u << pin;
    } else {
        port->BSRR = 1u << (pin + 16);
    }
}

static void init_pins(void) {
    RCC->IOPENR |= RCC_IOPENR_GPIOAEN | RCC_IOPENR_GPIOBEN;

    uint32_t port_a_outputs = SEGMENT_PINS | (1u << COLON_PIN) | (1u << RIGHT_LIGHT_PIN);
    uint32_t port_b_outputs = DIGIT_PINS | (1u << LEFT_LIGHT_PIN);
    // Low before they become outputs, so no digit or light flashes at start-up.
    GPIOA->BSRR = port_a_outputs << 16;
    GPIOB->BSRR = port_b_outputs << 16;
    set_pin_fields(&GPIOA->MODER, port_a_outputs, GPIO_MODE_OUTPUT);
    set_pin_fields(&GPIOB->MODER, port_b_outputs, GPIO_MODE_OUTPUT);
    set_pin_fields(&GPIOB->MODER, BUTTON_PINS, GPIO_MODE_INPUT);
    set_pin_fields(&GPIOB->PUPDR, ACTIVE_LOW_BUTTON_PINS, GPIO_PULL_UP);

    // Every button edge wakes the MCU from Stop. The handlers only clear the flag; the
    // main loop reads the pins.
    RCC->APB2ENR |= RCC_APB2ENR_SYSCFGEN;
    SYSCFG->EXTICR[0] = PORT_B_EXTI_SOURCE * 0x1111u;  // lines 0-3 from port B
    EXTI->RTSR |= 1u << LIGHT_BUTTON_PIN;
    EXTI->FTSR |= ACTIVE_LOW_BUTTON_PINS;
    EXTI->IMR |= BUTTON_PINS;
    NVIC_EnableIRQ(EXTI0_1_IRQn);
    NVIC_EnableIRQ(EXTI2_3_IRQn);
}

static void rtc_unlock(void) {
    RTC->WPR = RTC_UNLOCK_KEY_1;
    RTC->WPR = RTC_UNLOCK_KEY_2;
}

static void rtc_lock(void) {
    RTC->WPR = RTC_LOCK_KEY;
}

static uint32_t to_bcd(uint32_t value) {
    return ((value / 10) << 4) | (value % 10);
}

static uint32_t from_bcd(uint32_t bcd) {
    return (bcd >> 4) * 10 + (bcd & 0xFu);
}

// Writes the calendar; the RTC must be unlocked.
static void rtc_write_calendar(uint32_t seconds) {
    struct date_time time = calendar_from_seconds(seconds);
    RTC->ISR |= RTC_ISR_INIT;
    // Takes about two RTC clock cycles; the clock is known to run (start_rtc_clock).
    while (!(RTC->ISR & RTC_ISR_INITF)) {
    }
    // RM0367 asks for the two prescalers in two separate writes.
    RTC->PRER = RTC_SYNC_PREDIV;
    RTC->PRER |= (RTC_ASYNC_PREDIV << RTC_PRER_PREDIV_A_Pos);
    RTC->TR = (to_bcd(time.hour) << RTC_TR_HU_Pos) | (to_bcd(time.minute) << RTC_TR_MNU_Pos)
              | (to_bcd(time.second) << RTC_TR_SU_Pos);
    RTC->DR = (to_bcd(time.year - CALENDAR_FIRST_YEAR) << RTC_DR_YU_Pos)
              | ((uint32_t)calendar_weekday(seconds) << RTC_DR_WDU_Pos)
              | (to_bcd(time.month) << RTC_DR_MU_Pos) | (to_bcd(time.day) << RTC_DR_DU_Pos);
    RTC->ISR &= ~RTC_ISR_INIT;
}

static bool start_rtc_clock(void) {
    // RCC_CSR's RTC bits survive resets, so the crystal only starts after power loss.
    if (RCC->CSR & RCC_CSR_RTCEN) {
        return true;
    }
    // High drive: the crystal's 70 kΩ maximum ESR needs about 2.2 µA/V of gain, more
    // than the lower drive levels give (ST AN2867).
    RCC->CSR |= RCC_CSR_LSEDRV;
    RCC->CSR |= RCC_CSR_LSEON;
    uint32_t attempts = 0;
    while (!(RCC->CSR & RCC_CSR_LSERDY)) {
        attempts++;
        if (attempts == LSE_START_ATTEMPTS) {
            return false;
        }
    }
    RCC->CSR |= RCC_CSR_RTCSEL_LSE;
    RCC->CSR |= RCC_CSR_RTCEN;
    return true;
}

static bool init_rtc(void) {
    RCC->APB1ENR |= RCC_APB1ENR_PWREN;
    PWR->CR |= PWR_CR_DBP;  // stays set, for the RTC and its backup registers
    if (!start_rtc_clock()) {
        return false;
    }
    rtc_unlock();
    // A flag rather than the RTC's INITS bit, which reads as unset in the year 2000.
    if (RTC->BKP2R != CLOCK_SET_MAGIC) {
        struct date_time start = {.year = INITIAL_YEAR, .month = 1, .day = 1};
        rtc_write_calendar(calendar_to_seconds(&start));
        RTC->BKP2R = CLOCK_SET_MAGIC;
    }
    // Read the counters directly: the shadow registers need a resync after every Stop.
    RTC->CR |= RTC_CR_BYPSHAD;
    rtc_lock();

    EXTI->IMR |= EXTI_IMR_IM17;  // alarm A reaches the CPU through EXTI line 17
    EXTI->RTSR |= EXTI_RTSR_RT17;
    NVIC_EnableIRQ(RTC_IRQn);
    return true;
}

static void init_stop_mode(void) {
    // Stop with the low-power regulator; the internal reference stays off in Stop and
    // the MCU wakes without waiting for it.
    PWR->CR = (PWR->CR & ~PWR_CR_PDDS) | PWR_CR_LPSDSR | PWR_CR_ULP | PWR_CR_FWU;
}

bool board_init(void) {
    init_pins();
    init_stop_mode();
    SysTick_Config(CORE_CLOCK_HZ / 1000u);
    return init_rtc();
}

uint32_t board_millis(void) {
    return millis;
}

uint8_t board_pressed_buttons(void) {
    uint32_t levels = GPIOB->IDR;
    uint8_t pressed = 0;
    if (levels & (1u << LIGHT_BUTTON_PIN)) {
        pressed |= 1u << BUTTON_LIGHT;
    }
    if (!(levels & (1u << MODE_BUTTON_PIN))) {
        pressed |= 1u << BUTTON_MODE;
    }
    if (!(levels & (1u << START_BUTTON_PIN))) {
        pressed |= 1u << BUTTON_START;
    }
    if (!(levels & (1u << RESET_BUTTON_PIN))) {
        pressed |= 1u << BUTTON_RESET;
    }
    return pressed;
}

uint64_t board_clock_now(void) {
    uint32_t subseconds;
    uint32_t time;
    uint32_t date;
    // With BYPSHAD the counters can tick between reads, so read until two passes agree.
    do {
        subseconds = RTC->SSR;
        time = RTC->TR;
        date = RTC->DR;
    } while (subseconds != RTC->SSR || time != RTC->TR || date != RTC->DR);

    struct date_time now = {
        .year = (uint16_t)(CALENDAR_FIRST_YEAR + from_bcd((date >> RTC_DR_YU_Pos) & 0xFFu)),
        .month = (uint8_t)from_bcd((date >> RTC_DR_MU_Pos) & 0x1Fu),
        .day = (uint8_t)from_bcd((date >> RTC_DR_DU_Pos) & 0x3Fu),
        .hour = (uint8_t)from_bcd((time >> RTC_TR_HU_Pos) & 0x3Fu),
        .minute = (uint8_t)from_bcd((time >> RTC_TR_MNU_Pos) & 0x7Fu),
        .second = (uint8_t)from_bcd((time >> RTC_TR_SU_Pos) & 0x7Fu),
    };
    // The subsecond counter counts down from RTC_SYNC_PREDIV within each second.
    uint32_t ticks_into_second = 0;
    if (subseconds <= RTC_SYNC_PREDIV) {
        ticks_into_second = RTC_SYNC_PREDIV - subseconds;
    }
    return (uint64_t)calendar_to_seconds(&now) * TICKS_PER_SECOND + ticks_into_second;
}

void board_clock_set(uint64_t now) {
    rtc_unlock();
    rtc_write_calendar((uint32_t)(now / TICKS_PER_SECOND));
    rtc_lock();
}

static void disable_alarm(void) {
    RTC->CR &= ~(RTC_CR_ALRAE | RTC_CR_ALRAIE);
    RTC->ISR &= ~RTC_ISR_ALRAF;
}

void board_alarm_set(uint64_t time) {
    struct date_time at = calendar_from_seconds((uint32_t)(time / TICKS_PER_SECOND));
    uint32_t subseconds = RTC_SYNC_PREDIV - (uint32_t)(time % TICKS_PER_SECOND);
    rtc_unlock();
    disable_alarm();
    // Set within about two RTC clock cycles of disabling the alarm.
    while (!(RTC->ISR & RTC_ISR_ALRAWF)) {
    }
    // Matches day of month, hour, minute, second and subsecond; the timer is under 100
    // minutes, so the day of month is unambiguous.
    RTC->ALRMAR = (to_bcd(at.day) << RTC_ALRMAR_DU_Pos) | (to_bcd(at.hour) << RTC_ALRMAR_HU_Pos)
                  | (to_bcd(at.minute) << RTC_ALRMAR_MNU_Pos) | (to_bcd(at.second) << RTC_ALRMAR_SU_Pos);
    RTC->ALRMASSR = (RTC_ALARM_SUBSECOND_BITS << RTC_ALRMASSR_MASKSS_Pos) | subseconds;
    RTC->CR |= RTC_CR_ALRAE | RTC_CR_ALRAIE;
    rtc_lock();
}

void board_alarm_cancel(void) {
    rtc_unlock();
    disable_alarm();
    rtc_lock();
}

void board_show(const struct display_frame *frame) {
    for (int digit = 0; digit < DIGIT_COUNT; digit++) {
        shown_digits[digit] = frame->digits[digit];
    }
    write_pin(GPIOA, COLON_PIN, frame->is_colon_on);
    write_pin(GPIOA, RIGHT_LIGHT_PIN, frame->is_right_light_on);
    write_pin(GPIOB, LEFT_LIGHT_PIN, frame->is_left_light_on);
}

void board_wait_for_tick(void) {
    __WFI();
}

void board_stop(void) {
    struct display_frame blank = {0};
    board_show(&blank);
    GPIOB->BSRR = DIGIT_PINS << 16;
    GPIOA->BSRR = SEGMENT_PINS << 16;

    // With interrupts masked, an edge that arrives after the check still ends the WFI.
    __disable_irq();
    if (board_pressed_buttons() == 0) {
        PWR->CR |= PWR_CR_CWUF;
        SCB->SCR |= SCB_SCR_SLEEPDEEP_Msk;
        __WFI();
        SCB->SCR &= ~SCB_SCR_SLEEPDEEP_Msk;
    }
    __enable_irq();
}

uint32_t board_load_timer_default(void) {
    if (RTC->BKP0R != SETTINGS_MAGIC) {
        return 0;
    }
    return RTC->BKP1R;
}

void board_save_timer_default(uint32_t seconds) {
    RTC->BKP1R = seconds;
    RTC->BKP0R = SETTINGS_MAGIC;
}

// Multiplexes the display: one digit per millisecond, each lit a quarter of the time.
void SysTick_Handler(void) {
    millis++;
    GPIOB->BSRR = DIGIT_PINS << 16;  // digit off before its segments change, so none ghost
    refreshed_digit = (uint8_t)((refreshed_digit + 1) % DIGIT_COUNT);
    uint32_t segments = shown_digits[refreshed_digit];
    GPIOA->BSRR = segments | ((~segments & SEGMENT_PINS) << 16);
    if (segments != 0) {
        GPIOB->BSRR = 1u << (FIRST_DIGIT_PIN + refreshed_digit);
    }
}

void EXTI0_1_IRQHandler(void) {
    EXTI->PR = EXTI_PR_PIF0 | EXTI_PR_PIF1;
}

void EXTI2_3_IRQHandler(void) {
    EXTI->PR = EXTI_PR_PIF2 | EXTI_PR_PIF3;
}

void RTC_IRQHandler(void) {
    RTC->ISR &= ~RTC_ISR_ALRAF;
    EXTI->PR = EXTI_PR_PIF17;
}
