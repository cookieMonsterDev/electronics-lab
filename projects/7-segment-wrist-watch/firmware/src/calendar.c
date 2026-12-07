#include "calendar.h"

#include <stdbool.h>

// 2000-01-01 was a Saturday.
#define FIRST_DAY_WEEKDAY 6

static bool is_leap_year(uint16_t year) {
    // 2000 is a leap year and 2100 is outside the range, so every fourth year is one.
    return year % 4 == 0;
}

static uint16_t days_in_year(uint16_t year) {
    if (is_leap_year(year)) {
        return 366;
    }
    return 365;
}

uint8_t calendar_days_in_month(uint16_t year, uint8_t month) {
    static const uint8_t days[12] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    if (month == 2 && is_leap_year(year)) {
        return 29;
    }
    return days[month - 1];
}

// Each four-year block from 2000 starts with a leap year.
#define DAYS_PER_FOUR_YEARS (4u * 365u + 1u)

static uint32_t days_before_year(uint16_t year) {
    uint32_t years = year - CALENDAR_FIRST_YEAR;
    return years * 365u + (years + 3u) / 4u;
}

static uint32_t days_since_epoch(uint16_t year, uint8_t month, uint8_t day) {
    uint32_t days = days_before_year(year);
    for (uint8_t m = 1; m < month; m++) {
        days += calendar_days_in_month(year, m);
    }
    return days + day - 1;
}

uint32_t calendar_to_seconds(const struct date_time *time) {
    uint32_t days = days_since_epoch(time->year, time->month, time->day);
    return days * SECONDS_PER_DAY + time->hour * 3600u + time->minute * 60u + time->second;
}

struct date_time calendar_from_seconds(uint32_t seconds) {
    uint32_t days = seconds / SECONDS_PER_DAY;
    uint32_t second_of_day = seconds % SECONDS_PER_DAY;
    struct date_time time = {
        .year = (uint16_t)(CALENDAR_FIRST_YEAR + days / DAYS_PER_FOUR_YEARS * 4u),
        .month = 1,
        .hour = (uint8_t)(second_of_day / 3600),
        .minute = (uint8_t)(second_of_day / 60 % 60),
        .second = (uint8_t)(second_of_day % 60),
    };
    days %= DAYS_PER_FOUR_YEARS;
    while (days >= days_in_year(time.year)) {
        days -= days_in_year(time.year);
        time.year++;
    }
    while (days >= calendar_days_in_month(time.year, time.month)) {
        days -= calendar_days_in_month(time.year, time.month);
        time.month++;
    }
    time.day = (uint8_t)(days + 1);
    return time;
}

uint8_t calendar_weekday(uint32_t seconds) {
    uint32_t days = seconds / SECONDS_PER_DAY;
    return (uint8_t)((days + FIRST_DAY_WEEKDAY - 1) % 7 + 1);
}
