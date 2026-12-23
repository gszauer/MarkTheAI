"""The calculator tool: arithmetic, and clock times and lengths of time.

Supports + - * / and parentheses on whole and decimal numbers. A result that
is a plain number has no commas, so it can go straight into another
calculation.

It also reads clock times and lengths of time. The text is lowercased and
its spaces dropped first, so these all read the same: `10:40 PM`, `10:40pm`,
`10:40 p.m.`, `10.40pm`; also `10pm`, `22:40` (a time with no am or pm is a
24-hour time), `noon` and `midnight`. A length is a number with a unit:
`90 minutes`, `1 hour 30 minutes`, `1h30`, `45 min`, `2 hrs`.

    calc (10:40 PM + 11:15 PM + 10:55 PM + 11:30 PM) / 4     -> 11:05 PM      an average time
    calc 7:10 AM - 11:15 PM                                  -> 7 hours 55 minutes   from the second to the first
    calc 9:00 PM + 1 hour 30 minutes                         -> 10:30 PM
    calc 45 minutes + 1 hour 20 minutes                      -> 2 hours 5 minutes

A time minus a time is how long from the second to the first, going forward,
so it crosses midnight. An average of times that lie more than twelve hours
apart is taken across midnight: 11:30 PM and 12:15 AM average to 11:53 PM.
A plain number cannot be added to a time or a length, because it has no unit.
The Swift calculator in the app (`iOSApp/Sources/Utilities.swift`) reads and
answers the same way.
"""

from __future__ import annotations

import math
import re


class CalcError(Exception):
    pass


UNREADABLE = "That calculation could not be read."
NO_UNIT = "Give a length of time its unit, like 9:00 PM + 2 hours."
CLOCKS = ("Clock times can be averaged, like (9:00 PM + 9:20 PM) / 2, or subtracted, "
          "like 9:20 PM - 9:00 PM.")
DAY = 1440
EPS = 1e-9

_COMMA_IN_NUMBER = re.compile(r"(?<=\d),(?=\d{3}(?!\d))")
_SPACE_BETWEEN_DIGITS = re.compile(r"(?<=[\d.])\s+(?=[\d.])")
_HOUR_UNITS = ("hours", "hour", "hrs", "hr", "h")
_MINUTE_UNITS = ("minutes", "minute", "mins", "min", "m")


def normalize(expression: str) -> str:
    """Lowercase, drop spaces (two numbers with only a space between them stay apart, and so
    cannot be read), and spell am and pm one way."""
    text = _COMMA_IN_NUMBER.sub("", expression)
    text = text.replace("×", "*").replace("÷", "/").replace("−", "-").lower()
    text = _SPACE_BETWEEN_DIGITS.sub("~", text)
    text = re.sub(r"\s+", "", text)
    text = text.replace("a.m.", "am").replace("p.m.", "pm").replace("a.m", "am").replace("p.m", "pm")
    return re.sub(r"(?<=[a-z])and(?=\d)", "", text)


class _Value:
    """A number, a length of time in minutes, or a sum of clock times in minutes after midnight.
    `degree` counts the clock times in it: 1 for a time, 2 for two times added, 0 for a length."""

    __slots__ = ("v", "degree", "length")

    def __init__(self, v: float, degree: float = 0.0, length: bool = False):
        self.v, self.degree, self.length = v, degree, length

    @property
    def plain(self) -> bool:
        return abs(self.degree) < EPS and not self.length


def _timed(v: float, degree: float) -> _Value:
    return _Value(v, 0.0, True) if abs(degree) < EPS else _Value(v, degree)


class _Parser:
    def __init__(self, text: str, shift: bool):
        self.s, self.i, self.shift, self.clocks = text, 0, shift, []

    def peek(self) -> str:
        return self.s[self.i] if self.i < len(self.s) else ""

    def take(self, word: str) -> bool:
        if self.s.startswith(word, self.i):
            self.i += len(word)
            return True
        return False

    def digits(self) -> str:
        start = self.i
        while self.i < len(self.s) and self.s[self.i] in "0123456789":
            self.i += 1
        return self.s[start:self.i]

    def clock(self, minutes: float) -> _Value:
        self.clocks.append(minutes)
        if self.shift and minutes < DAY / 2:
            minutes += DAY
        return _Value(minutes, 1.0)

    def suffix(self, short: bool) -> str:
        for word in ("am", "pm") + (("a", "p") if short else ()):
            if self.take(word):
                return word[0]
        return ""

    def literal(self) -> _Value:
        for word, minutes in (("noon", 720), ("midnight", 0)):
            if self.take(word):
                return self.clock(minutes)
        whole = self.digits()
        frac = ""
        if self.peek() == ".":
            self.i += 1
            frac = self.digits()
            if not frac and not whole:
                raise CalcError(UNREADABLE)
        if not whole and not frac:
            raise CalcError(UNREADABLE)
        if not frac and self.peek() == ":":                    # 10:40, 10:40pm, 22:40
            self.i += 1
            mm = self.digits()
            if len(mm) != 2 or len(whole) > 2:
                raise CalcError(UNREADABLE)
            return self.hour_minute(int(whole), int(mm), self.suffix(short=True))
        if len(frac) == 2 and len(whole) <= 2:                  # 10.40pm
            mark = self.i
            half = self.suffix(short=False)
            if half:
                return self.hour_minute(int(whole or "0"), int(frac), half)
            self.i = mark
        if not frac and len(whole) <= 2:                        # 10pm
            half = self.suffix(short=False)
            if half:
                return self.hour_minute(int(whole), 0, half)
        n = float((whole or "0") + ("." + frac if frac else ""))
        for unit in _HOUR_UNITS:                               # 2 hours, 1h30, 1 hour 30 minutes
            if self.take(unit):
                total = n * 60
                mark = self.i
                more = self.digits()
                if more:
                    self.take("and")
                    if any(self.take(u) for u in _MINUTE_UNITS) or not self.peek().isalpha():
                        return _Value(total + int(more), 0.0, True)
                self.i = mark
                return _Value(total, 0.0, True)
        for unit in _MINUTE_UNITS:
            if self.take(unit):
                return _Value(n, 0.0, True)
        if self.peek().isalpha():
            raise CalcError(UNREADABLE)
        return _Value(n)

    def hour_minute(self, hour: int, minute: int, half: str) -> _Value:
        if minute > 59:
            raise CalcError(UNREADABLE)
        if half:
            if not 1 <= hour <= 12:
                raise CalcError(UNREADABLE)
            hour = hour % 12 + (12 if half == "p" else 0)
        elif hour > 23:
            raise CalcError(UNREADABLE)
        return self.clock(hour * 60 + minute)

    def atom(self) -> _Value:
        c = self.peek()
        if c in "+-" and c:
            self.i += 1
            v = self.atom()
            return v if c == "+" else _Value(-v.v, -v.degree, v.length)
        if c == "(":
            self.i += 1
            v = self.sum()
            if self.peek() != ")":
                raise CalcError(UNREADABLE)
            self.i += 1
            return v
        return self.literal()

    def product(self) -> _Value:
        v = self.atom()
        while self.peek() in ("*", "/") and self.peek():
            op = self.peek()
            self.i += 1
            w = self.atom()
            if op == "*":
                if v.plain and w.plain:
                    v = _Value(v.v * w.v)
                elif v.plain or w.plain:
                    t, n = (w, v.v) if v.plain else (v, w.v)
                    v = _Value(t.v * n, 0.0, True) if t.length else _timed(t.v * n, t.degree * n)
                else:
                    raise CalcError(CLOCKS)
            else:
                if abs(w.v) < EPS and (w.plain or w.length):
                    raise CalcError("Cannot divide by zero.")
                if w.plain:
                    v = _Value(v.v / w.v, 0.0, True) if v.length else (
                        _Value(v.v / w.v) if v.plain else _timed(v.v / w.v, v.degree / w.v))
                elif v.length and w.length:
                    v = _Value(v.v / w.v)
                else:
                    raise CalcError(CLOCKS)
        return v

    def sum(self) -> _Value:
        v = self.product()
        while self.peek() in ("+", "-") and self.peek():
            op = self.peek()
            self.i += 1
            w = self.product()
            if v.plain and w.plain:
                v = _Value(v.v + w.v if op == "+" else v.v - w.v)
                continue
            if v.plain or w.plain:
                raise CalcError(NO_UNIT)
            if op == "+":
                v = _timed(v.v + w.v, v.degree + w.degree)
            else:
                gap = v.v - w.v
                if abs(v.degree - 1) < EPS and abs(w.degree - 1) < EPS and gap < 0:
                    gap += DAY
                v = _timed(gap, v.degree - w.degree)
        return v

    def whole(self) -> _Value:
        v = self.sum()
        if self.i != len(self.s) or not math.isfinite(v.v):
            raise CalcError(UNREADABLE)
        return v


def _round(x: float) -> int:
    return math.floor(x + 0.5)


def format_number(value: float) -> str:
    if abs(value - round(value)) < 1e-9:
        return str(int(round(value)))
    return format(value, ".10g")


def format_clock(minutes: float) -> str:
    m = _round(minutes) % DAY
    hour = m // 60
    return f"{hour % 12 or 12}:{m % 60:02d} {'AM' if hour < 12 else 'PM'}"


def format_length(minutes: float) -> str:
    m = _round(abs(minutes))
    hours, rest = divmod(m, 60)
    parts = [f"{hours} hour{'s' if hours != 1 else ''}"] if hours else []
    if rest or not hours:
        parts.append(f"{rest} minute{'s' if rest != 1 else ''}")
    return ("-" if minutes < 0 and m else "") + " ".join(parts)


def evaluate(expression: str) -> str:
    text = expression.strip()
    if not text:
        raise CalcError("calc needs a calculation, such as 320 + 450.")
    if len(text) > 500:
        raise CalcError(UNREADABLE)
    text = normalize(text)
    first = _Parser(text, shift=False)
    v = first.whole()
    if v.plain:
        return format_number(v.v)
    if v.length:
        return format_length(v.v)
    if abs(v.degree - 1) > EPS:
        raise CalcError(CLOCKS)
    if len(first.clocks) > 1 and max(first.clocks) - min(first.clocks) > DAY / 2:
        v = _Parser(text, shift=True).whole()
    return format_clock(v.v)
