"""The date tool. Three forms, each starting from a date, `today` or `now`.

    date today + 3 weeks          shift       -> Tue 2026-12-15
    date now - 2 hours            shift       -> Tue 2026-11-24 7:12 AM
    date today next Fri           find a day  -> Fri 2026-11-27
    date today to 2027-03-03      count       -> 99 days
    date 2027-03-03               (no change) -> Wed 2027-03-03
"""

from __future__ import annotations

import calendar
import re
from datetime import datetime, timedelta

WEEKDAY_ABBR = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
_WEEKDAY_NAMES = {
    "mon": 0, "monday": 0,
    "tue": 1, "tues": 1, "tuesday": 1,
    "wed": 2, "wednesday": 2,
    "thu": 3, "thur": 3, "thurs": 3, "thursday": 3,
    "fri": 4, "friday": 4,
    "sat": 5, "saturday": 5,
    "sun": 6, "sunday": 6,
}
_UNITS = {
    "minute": "minutes", "minutes": "minutes",
    "hour": "hours", "hours": "hours",
    "day": "days", "days": "days",
    "week": "weeks", "weeks": "weeks",
    "month": "months", "months": "months",
    "year": "years", "years": "years",
}
_DATE_RE = re.compile(r"^(\d{4})-(\d{2})-(\d{2})$")
_TIME_RE = re.compile(r"^(\d{1,2}):(\d{2})$")

UNREADABLE = "That date request could not be read."


class DateError(Exception):
    pass


def clock_time(dt: datetime) -> str:
    hour = dt.hour % 12 or 12
    return f"{hour}:{dt.minute:02d} {'AM' if dt.hour < 12 else 'PM'}"


def format_date(dt: datetime) -> str:
    return f"{WEEKDAY_ABBR[dt.weekday()]} {dt:%Y-%m-%d}"


def format_datetime(dt: datetime) -> str:
    return f"{format_date(dt)} {clock_time(dt)}"


def _add_months(dt: datetime, months: int) -> datetime:
    index = dt.month - 1 + months
    year = dt.year + index // 12
    month = index % 12 + 1
    day = min(dt.day, calendar.monthrange(year, month)[1])
    return dt.replace(year=year, month=month, day=day)


def _read_point(tokens: list[str], now: datetime) -> tuple[datetime, bool, int]:
    """Read a starting point. Returns (moment, has a clock time, tokens used)."""
    if not tokens:
        raise DateError(UNREADABLE)
    word = tokens[0].lower()
    if word == "today":
        return now.replace(hour=0, minute=0, second=0, microsecond=0), False, 1
    if word == "now":
        return now.replace(second=0, microsecond=0), True, 1
    m = _DATE_RE.match(tokens[0])
    if not m:
        raise DateError(UNREADABLE)
    try:
        moment = datetime(int(m[1]), int(m[2]), int(m[3]))
    except ValueError:
        raise DateError(UNREADABLE) from None
    if len(tokens) >= 3:
        t = _TIME_RE.match(tokens[1])
        half = tokens[2].upper()
        if t and half in ("AM", "PM"):
            hour, minute = int(t[1]), int(t[2])
            if not (1 <= hour <= 12 and 0 <= minute <= 59):
                raise DateError(UNREADABLE)
            hour = hour % 12 + (12 if half == "PM" else 0)
            return moment.replace(hour=hour, minute=minute), True, 3
    return moment, False, 1


def evaluate(request: str, now: datetime) -> str:
    tokens = request.split()
    start, has_time, used = _read_point(tokens, now)
    rest = tokens[used:]

    if not rest:
        return format_datetime(start) if has_time else format_date(start)

    op = rest[0].lower()

    if op in ("+", "-"):
        if len(rest) != 3 or not rest[1].isdigit() or rest[2].lower() not in _UNITS:
            raise DateError(UNREADABLE)
        amount = int(rest[1]) * (1 if op == "+" else -1)
        unit = _UNITS[rest[2].lower()]
        if unit in ("minutes", "hours") and not has_time:
            # "today - 2 hours" means two hours before now.
            start, has_time = now.replace(second=0, microsecond=0), True
        try:
            if unit == "months":
                moved = _add_months(start, amount)
            elif unit == "years":
                moved = _add_months(start, amount * 12)
            else:
                moved = start + timedelta(**{unit: amount})
        except (OverflowError, ValueError):
            raise DateError(UNREADABLE) from None
        return format_datetime(moved) if has_time else format_date(moved)

    if op in ("next", "last"):
        if len(rest) != 2 or rest[1].lower() not in _WEEKDAY_NAMES:
            raise DateError(UNREADABLE)
        target = _WEEKDAY_NAMES[rest[1].lower()]
        day = start.replace(hour=0, minute=0)
        if op == "next":
            delta = (target - day.weekday() - 1) % 7 + 1
            return format_date(day + timedelta(days=delta))
        delta = (day.weekday() - target - 1) % 7 + 1
        return format_date(day - timedelta(days=delta))

    if op == "to":
        end, _, used_end = _read_point(rest[1:], now)
        if len(rest) != 1 + used_end:
            raise DateError(UNREADABLE)
        days = (end.date() - start.date()).days
        return f"{days} day" if abs(days) == 1 else f"{days} days"

    raise DateError(UNREADABLE)
