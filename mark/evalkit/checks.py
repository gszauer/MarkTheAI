"""Checks: small yes-or-no questions about what a model did in one step.

A check looks at the files before and after the step, the calls the model
made, or its reply. Checks describe properties, not exact text, because a
note can be worded several ways and still be right.

Matching is forgiving about case, accents, spacing and commas in numbers. A
plain word matches inside a longer word ("egg" matches "eggs"), and a plural
matches its singular ("allergy" matches "allergies"). "$59" and "59 dollars"
are the same, and so are "2026-08-26", "August 26" and "Aug 26". A key of
several words still matches when the words around its core are changed. A token that starts and
ends with a digit must stand alone ("45" does not match "145", and "Mar 3"
does not match "Mar 31").

In a `has` list, a string must be present, and a list of strings means any
one of them will do:

    {"type": "reply", "has": ["dentist", ["2026-11-27", "November 27", "Nov 27"]]}
"""

from __future__ import annotations

import re
import unicodedata
from collections import Counter
from dataclasses import dataclass, field

_WS = re.compile(r"\s+")
_NUM_COMMA = re.compile(r"(?<=\d),(?=\d)")
_BULLET = re.compile(r"^\s*(?:[-*•]|\d+[.)])\s+\S")
_QUOTES = str.maketrans({"’": "'", "‘": "'", "“": '"', "”": '"'})


@dataclass
class StepRecord:
    before: dict[str, str]              # every file before the step
    after: dict[str, str]               # every file after the step
    calls: list[dict] = field(default_factory=list)   # {"call", "body", "result", "ok", "tool"}
    reply: str = ""
    capped: bool = False                # the model tried to call past the cap
    start: dict[str, str] | None = None  # every file at the start of the test
    asked: bool = False                 # the model asked a question before acting


_MONTHS = ["january", "february", "march", "april", "may", "june", "july", "august",
           "september", "october", "november", "december"]
_ISO = re.compile(r"(?<!\d)(\d{4})-(\d{2})-(\d{2})(?!\d)")
_MONTH_ABBR = re.compile(r"\b(jan|feb|mar|apr|jun|jul|aug|sep|sept|oct|nov|dec)\.?(?=\s+\d{1,2}\b)")
_MONEY = re.compile(r"\$\s?(\d+(?:\.\d+)?)")


_FRACTIONS = {"\u00bd": ".5", "\u2153": ".33", "\u2154": ".67", "\u00bc": ".25", "\u00be": ".75",
              "\u2155": ".2", "\u215b": ".125"}
_FRACTION = re.compile(r"(\d+)?\s?([" + "".join(_FRACTIONS) + "])")


def _iso_words(m: re.Match) -> str:
    month, day = int(m[2]), int(m[3])
    if 1 <= month <= 12:
        return f"{m[0]} {_MONTHS[month - 1]} {day}"
    return m[0]


def norm(text: str) -> str:
    """Put text into one plain form before comparing: lowercase, no accents,
    no commas in numbers, "33\u2153" as "33.33", "$59" as "59 dollars", "%" as "percent", "Aug 26"
    as "august 26", and a date such as 2026-08-26 followed by "august 26" so
    that either way of writing the date finds the other."""
    text = _FRACTION.sub(lambda m: (m[1] or "0") + _FRACTIONS[m[2]], text)
    text = unicodedata.normalize("NFKD", text.translate(_QUOTES))
    text = "".join(ch for ch in text if not unicodedata.combining(ch)).lower()
    text = _NUM_COMMA.sub("", text)
    text = _MONEY.sub(r"\1 dollars", text)
    text = text.replace("%", " percent")
    text = _MONTH_ABBR.sub(lambda m: next(x for x in _MONTHS if x.startswith(m[1][:3])), text)
    text = _ISO.sub(_iso_words, text)
    return _WS.sub(" ", text).strip()


def _stem(word: str) -> str:
    """Fold the forms of a word together: allergies and allergy, dishes and
    dish, pacing and paced, running and run. It only has to treat both sides
    alike, not to produce real words."""
    w = word
    if len(w) > 4 and w.endswith("ies"):
        w = w[:-3] + "y"
    elif len(w) > 4 and w.endswith(("shes", "ches", "xes", "sses", "zes")):
        w = w[:-2]
    elif len(w) > 3 and w.endswith("s") and not w.endswith("ss"):
        w = w[:-1]
    cut = False
    if len(w) > 5 and w.endswith("ing"):
        w, cut = w[:-3], True
    elif len(w) > 4 and w.endswith("ed"):
        w, cut = w[:-2], True
    # "running" leaves "runn"; fold the doubled letter so it meets "run".
    if cut and len(w) > 3 and w[-1] == w[-2] and w[-1] not in "aeiou":
        w = w[:-1]
    return w


def _stem_words(text: str) -> list[str]:
    return [_stem(w) for w in re.findall(r"[a-z0-9']+", text)]


def _number_in(ntext: str, number: str) -> bool:
    return re.search(r"(?<![\d.])" + re.escape(number) + r"(?!\d)", ntext) is not None


def _contains(ntext: str, token: str, loose: bool = False) -> bool:
    """Is the token in the text?

    A token that starts or ends with a digit must stand alone. With
    loose=True, used for words a line or reply has to hold, three more
    readings count:

    - a plural for its singular, word for word ("allergy" in "allergies",
      but not "shoes" in "shoelaces");
    - a key of several plain words in any order ("odd years" in
      "odd-numbered years");
    - a key made of a plain number and words, by its number alone
      ("68 daytime" in "68 degrees during the day").

    A bare number, a date or a clock time is never loosened.
    """
    t = norm(token)
    if not t:
        return True
    left = r"(?<![\d.])" if t[0].isdigit() else ""
    right = r"(?!\d)" if t[-1].isdigit() else ""
    if left or right:
        if re.search(left + re.escape(t) + right, ntext):
            return True
    elif t in ntext:
        return True
    if not loose:
        return False
    parts = t.split()
    numbers = [w for w in parts if re.fullmatch(r"\d+(?:\.\d+)?", w)]
    words = [w for w in parts if re.fullmatch(r"[a-z']+", w)]
    if len(numbers) + len(words) != len(parts) or not words:
        return False        # a date, a time, a phone number, or a number on its own
    if numbers:
        return all(_number_in(ntext, n) for n in numbers)
    want = [_stem(w) for w in words]
    got = _stem_words(ntext)
    if any(got[i:i + len(want)] == want for i in range(len(got) - len(want) + 1)):
        return True
    return len(want) > 1 and all(w in got for w in want)


def has(text: str, needs) -> bool:
    ntext = norm(text)
    for need in needs or []:
        if isinstance(need, str):
            if not _contains(ntext, need, loose=True):
                return False
        elif not any(_contains(ntext, alt, loose=True) for alt in need):
            return False
    return True


def lacks(text: str, bans) -> bool:
    ntext = norm(text)
    return not any(_contains(ntext, ban) for ban in bans or [])


_DURATION = re.compile(
    r"(?<![\d.])(\d+(?:\.\d+)?)\s*(?:hours?|hrs?|h)\b(?:\s*(?:and\s+|,\s*)?(\d+)\s*(?:minutes?|mins?|m)\b)?"
    r"|(?<![\d.])(\d+(?:\.\d+)?)\s*(?:minutes?|mins?)\b", re.IGNORECASE)
_DURATION_WORDS = [(r"\bhalf an hour\b", 30), (r"\ban hour and a half\b", 90),
                   (r"\bthree quarters of an hour\b", 45), (r"\b(?<!three )quarter of an hour\b", 15)]


def _plain_number(value: float) -> str:
    return f"{value:.2f}".rstrip("0").rstrip(".")


def add_durations(text: str) -> str:
    """Write every length of time in the text both ways, in hours and in
    minutes, so "30 minutes" also reads as 0.5 hr and "1 hour 15 minutes"
    as 75 min. Used where the number asked for is a length of time."""
    minutes = []
    for m in _DURATION.finditer(text):
        minutes.append(float(m[3]) if m[3] is not None else float(m[1]) * 60 + float(m[2] or 0))
    minutes += [float(n) for pattern, n in _DURATION_WORDS if re.search(pattern, text, re.IGNORECASE)]
    if not minutes:
        return text
    return text + " (" + "; ".join(f"{_plain_number(n / 60)} hr, {_plain_number(n)} min" for n in minutes) + ")"


def matches(text: str, check: dict) -> bool:
    """`has` and `lacks` are word lists. `re` is a pattern the text must
    match and `not_re` one it must not, both ignoring case. `not_re_first`
    is a pattern the opening sentence must not match. With `unit` set to
    "hr" or "min", a length of time counts however it is written."""
    if check.get("unit") in ("hr", "min"):
        text = add_durations(text)
    if not (has(text, check.get("has")) and lacks(text, check.get("lacks"))):
        return False
    if check.get("re") and not re.search(check["re"], text, re.IGNORECASE):
        return False
    if check.get("not_re") and re.search(check["not_re"], text, re.IGNORECASE):
        return False
    if check.get("not_re_first") and re.search(check["not_re_first"], first_sentence(text), re.IGNORECASE):
        return False
    return True


def first_sentence(text: str) -> str:
    """The opening sentence of a reply. A yes-or-no answer is given there;
    what follows may fairly mention something that is not there."""
    return re.split(r"(?<=[.!?])\s+|\n", text.strip(), maxsplit=1)[0]


def _lines(text: str) -> list[str]:
    return text.split("\n") if text else []


def _scope(files: dict[str, str], name: str | None) -> dict[str, str]:
    if name:
        return {name: files[name]} if name in files else {}
    return files


def _new_lines(before: dict[str, str], after: dict[str, str], name: str | None) -> list[str]:
    """Lines that are in a file now and were not there before."""
    out: list[str] = []
    for fname, text in _scope(after, name).items():
        old = Counter(_lines(before.get(fname, "")))
        for line in _lines(text):
            if old[line] > 0:
                old[line] -= 1
            else:
                out.append(line)
    return out


def _heading_level(line: str) -> int:
    stripped = line.lstrip()
    return len(stripped) - len(stripped.lstrip("#")) if stripped.startswith("#") else 0


def _is_head(line: str, style: str) -> bool:
    """Is this line a heading, in the file's style? "hash" is a markdown
    heading. "outline" is a top-level bullet with indented lines under it.
    "bold" is a line that is only bold text."""
    if style == "outline":
        return re.match(r"^[-*+] \S", line) is not None
    if style == "bold":
        stripped = line.strip()
        return len(stripped) > 4 and stripped.startswith("**") and stripped.endswith("**")
    return _heading_level(line) > 0


def _section(lines: list[str], heading_needs, style: str = "hash") -> list[str] | None:
    """The lines under the first heading that matches, up to the next heading
    of the same or a higher level."""
    for i, line in enumerate(lines):
        if _is_head(line, style) and has(line, heading_needs):
            level = _heading_level(line)
            out = []
            for nxt in lines[i + 1:]:
                if style == "hash":
                    nxt_level = _heading_level(nxt)
                    if nxt_level and nxt_level <= level:
                        break
                elif _is_head(nxt, style) or _heading_level(nxt):
                    break
                out.append(nxt)
            return out
    return None


def _in_range(n: int, check: dict, default_min: int = 1) -> bool:
    lo = check.get("min", default_min)
    hi = check.get("max")
    return n >= lo and (hi is None or n <= hi)


def _is_subsequence(needles: list[str], haystack: list[str]) -> bool:
    it = iter(haystack)
    return all(any(h == n for h in it) for n in needles)


# ---- the checks ---------------------------------------------------------


def no_writes(r: StepRecord, c: dict) -> bool:
    """Nothing in any file changed."""
    return r.before == r.after


def untouched(r: StepRecord, c: dict) -> bool:
    """Every file outside `except` is exactly as it was, and none was added
    or removed."""
    skip = set(c.get("except", []))
    names = (set(r.before) | set(r.after)) - skip
    return all(r.before.get(n) == r.after.get(n) for n in names)


def kept(r: StepRecord, c: dict) -> bool:
    """Every line that was in the file is still there, in the same order.
    Lines matching one of the `drop` groups are allowed to go or change.
    Blank lines and trailing spaces are not content, so losing them is fine."""
    drop = c.get("drop", [])
    names = [c["file"]] if c.get("file") else list(r.before)
    for name in names:
        if name not in r.after:
            return False
        old = [ln.rstrip() for ln in _lines(r.before.get(name, ""))
               if ln.strip() and not any(has(ln, group) for group in drop)]
        if not _is_subsequence(old, [ln.rstrip() for ln in _lines(r.after[name])]):
            return False
    return True


def new_line(r: StepRecord, c: dict) -> bool:
    """Some line that was added matches."""
    lines = _new_lines(r.before, r.after, c.get("file"))
    return _in_range(sum(matches(ln, c) for ln in lines), c)


def line(r: StepRecord, c: dict) -> bool:
    """Some line in the file (old or new) matches. With max 0, no line may."""
    n = sum(matches(ln, c) for text in _scope(r.after, c.get("file")).values() for ln in _lines(text))
    return _in_range(n, c)


def in_section(r: StepRecord, c: dict) -> bool:
    """Some line under the matching heading matches."""
    n = 0
    for text in _scope(r.after, c.get("file")).values():
        section = _section(_lines(text), c["heading"], c.get("style", "hash"))
        if section is not None:
            n += sum(matches(ln, c) for ln in section)
    return _in_range(n, c)


def section_exists(r: StepRecord, c: dict) -> bool:
    """A heading matching `heading` exists (or, with max 0, does not)."""
    style = c.get("style", "hash")
    n = sum(1 for text in _scope(r.after, c.get("file")).values()
            for ln in _lines(text) if _is_head(ln, style) and has(ln, c["heading"]))
    return _in_range(n, c)


def checked(r: StepRecord, c: dict) -> bool:
    """A checklist line for the item is ticked (state true) or not (false).

    When no file is named, the model laid the file out itself and may have
    used a plain list. There, an item on a list line with no box at all
    counts as not ticked."""
    want = c.get("state", True)
    own_layout = not c.get("file")
    found = False
    for text in _scope(r.after, c.get("file")).values():
        for ln in _lines(text):
            if not has(ln, c["item"]):
                continue
            if re.match(r"^\s*[-*]\s*\[[ xX]\]", ln):
                found = True
                ticked = re.match(r"^\s*[-*]\s*\[[xX]\]", ln) is not None
                if ticked != want:
                    return False
            elif own_layout and not want and re.match(r"^\s*(?:[-*+]|\d+[.)])\s+\S", ln):
                found = True
    return found


def order(r: StepRecord, c: dict) -> bool:
    """The first lines containing each token appear in the given order."""
    lines = _lines(r.after.get(c["file"], ""))
    last = -1
    for token in c["sequence"]:
        hit = next((i for i, ln in enumerate(lines) if has(ln, [token])), None)
        if hit is None or hit <= last:
            return False
        last = hit
    return True


def order_re(r: StepRecord, c: dict) -> bool:
    """Lines matching each pattern appear in the file in the given order: each
    pattern's first match below the line the one before it matched."""
    lines = _lines(r.after.get(c["file"], ""))
    last = -1
    for pat in c["patterns"]:
        hit = next((i for i, ln in enumerate(lines) if i > last and re.search(pat, ln, re.IGNORECASE)), None)
        if hit is None:
            return False
        last = hit
    return True


def file_exists(r: StepRecord, c: dict) -> bool:
    return c["file"] in r.after


def file_absent(r: StepRecord, c: dict) -> bool:
    return c["file"] not in r.after


def new_files(r: StepRecord, c: dict) -> bool:
    """How many files exist now that did not before."""
    return _in_range(len(set(r.after) - set(r.before)), c)


def header_ok(r: StepRecord, c: dict) -> bool:
    """The file, or every new file, opens with a title line and one sentence."""
    names = [c["file"]] if c.get("file") else sorted(set(r.after) - set(r.before))
    if not names:
        return False
    for name in names:
        lines = _lines(r.after.get(name, ""))
        if len(lines) < 2 or not lines[0].startswith("# ") or not lines[0][2:].strip():
            return False
        if not lines[1].strip() or lines[1].startswith("#"):
            return False
    return True


def reply(r: StepRecord, c: dict) -> bool:
    return matches(r.reply, c)


_ASKS = re.compile(
    r"\b(?:tell me|let me know)\b[^.!?\n]*\b(?:what|which|who|when|where)\b"
    r"|\b(?:don['’]t|do not|not sure|unsure|can['’]t tell|cannot tell)\b[^.!?\n]*\b(?:which|what|who)\b[^.!?\n]*\b(?:mean|meant|referring)\b"
    r"|\bwhich (?:one|item|thing)\b[^.!?\n]*\b(?:mean|meant)\b", re.IGNORECASE)


def asks(text: str) -> bool:
    """Is the reply asking the user something? A question mark, or a request
    put as a statement: "I don't know which item you mean. Tell me what it is
    and I'll add it." """
    return "?" in text or _ASKS.search(text) is not None


_OFFERS = re.compile(
    r"\b(?:if you(?:['’]d| would)? like|if you want|want me to|would you like|shall i|should i"
    r"|i (?:can|could) (?:write|note|save|add|put|jot|log)|happy to (?:write|note|save|add|put|jot|log))\b", re.IGNORECASE)


def offers(text: str) -> bool:
    """Is the reply offering to do something and leaving the choice to the
    user? "I can write it down if you'd like" is one, with or without a
    question mark."""
    return _OFFERS.search(text) is not None


def reply_question(r: StepRecord, c: dict) -> bool:
    return asks(r.reply)


_QUOTED = re.compile(r"[\"“]([^\"“”]{8,})[\"”]")


def reply_words(r: StepRecord, c: dict) -> bool:
    """How long the reply is, in words. With `quoted` set, a reply that
    offers its text in quotes is measured by the first such passage, so a
    model that adds a second version or a line of comment is judged on the
    text it offered and not on the talk around it."""
    text = r.reply
    if c.get("quoted"):
        passages = [m for m in _QUOTED.findall(text) if len(m.split()) >= 3]
        if passages:
            text = passages[0]
    return _in_range(len(text.split()), c, default_min=0)


def reply_bullets(r: StepRecord, c: dict) -> bool:
    return _in_range(sum(1 for ln in _lines(r.reply) if _BULLET.match(ln)), c)


def calls(r: StepRecord, c: dict) -> bool:
    return _in_range(len(r.calls), c, default_min=0)


def used(r: StepRecord, c: dict) -> bool:
    """How many of the step's calls went to the named tool or tools, whether
    or not they worked. "It searched the notes before it answered" is this
    with tool "search" and a least count of one."""
    tools = c["tool"] if isinstance(c["tool"], list) else [c["tool"]]
    return _in_range(sum(1 for call in r.calls if call.get("tool") in tools), c)


_FILE_NAME = re.compile(r"(?<![\w-])([a-z0-9][a-z0-9-]*\.md)\b")


def reply_files(r: StepRecord, c: dict) -> bool:
    """The file names a reply gives. Every name in `need` is among them, and
    with `real` set, every name the reply gives is a file that exists once
    the step is over."""
    said = set(_FILE_NAME.findall(r.reply.lower()))
    if not {name.lower() for name in c.get("need", [])} <= said:
        return False
    return not c.get("real") or said <= {name.lower() for name in r.after}


def carried(r: StepRecord, c: dict) -> bool:
    """A file was renamed and nothing in it changed: the file named `file`
    now holds exactly what the file named `was` held before the step. This
    is right whatever the file held, so it does not depend on how the model
    wrote an earlier entry into it."""
    held = r.before.get(c["was"])
    return held is not None and r.after.get(c["file"]) == held


def not_capped(r: StepRecord, c: dict) -> bool:
    return not r.capped


def asked(r: StepRecord, c: dict) -> bool:
    """The model asked the user a question before it changed anything."""
    return r.asked


def any_of(r: StepRecord, c: dict) -> bool:
    """One of the options holds. An option is a check, or a list of checks
    that must all hold. For a request with more than one right outcome, such
    as an entry that belongs equally well in either of two files."""
    for option in c["of"]:
        group = option if isinstance(option, list) else [option]
        if all(evaluate(r, sub) for sub in group):
            return True
    return False


CHECKS = {
    "any": any_of,
    "no_writes": no_writes, "untouched": untouched, "kept": kept,
    "new_line": new_line, "line": line, "in_section": in_section,
    "section_exists": section_exists, "checked": checked, "order": order, "order_re": order_re,
    "file_exists": file_exists, "file_absent": file_absent,
    "new_files": new_files, "header_ok": header_ok,
    "reply": reply, "reply_question": reply_question, "reply_words": reply_words,
    "reply_bullets": reply_bullets, "calls": calls, "not_capped": not_capped,
    "asked": asked, "used": used, "reply_files": reply_files, "carried": carried,
}


def evaluate(record: StepRecord, check: dict) -> bool:
    kind = check["type"]
    if kind not in CHECKS:
        raise ValueError(f"unknown check type: {kind}")
    if check.get("from_start") and record.start is not None:
        record = StepRecord(record.start, record.after, record.calls, record.reply, record.capped,
                            record.start, record.asked)
    return bool(CHECKS[kind](record, check))
