#ifndef CALENDAR_H
#define CALENDAR_H

#include <stdint.h>

// The RTC's two-digit year limits the calendar to 2000-2099.
#define CALENDAR_FIRST_YEAR 2000
#define CALENDAR_LAST_YEAR 2099
#define SECONDS_PER_DAY 86400u

struct date_time {
    uint16_t year;
    uint8_t month;  // 1-12
    uint8_t day;    // 1-31
    uint8_t hour;   // 0-23
    uint8_t minute;
    uint8_t second;
};

uint8_t calendar_days_in_month(uint16_t year, uint8_t month);

// Seconds since 2000-01-01 00:00:00. Fields must be in range.
uint32_t calendar_to_seconds(const struct date_time *time);

struct date_time calendar_from_seconds(uint32_t seconds);

// ISO weekday, 1 = Monday to 7 = Sunday, as the RTC stores it.
uint8_t calendar_weekday(uint32_t seconds);

#endif
