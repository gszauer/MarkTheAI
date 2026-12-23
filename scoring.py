"""Mark-Ex's own checks: small yes-or-no questions about what a model did in one step.

This file belongs to Mark-Ex and nothing else uses it. It began on 2026-12-10
as a copy of the main benchmark's checks (`mark/evalkit/checks.py`), so that
words, numbers and dates are matched the same forgiving way, and it has since
gone its own way: a check can look at a file the model named itself, and four
checks were added (`named`, `entries`, `grounded`, `table_ok`). A change here
changes no other eval, and a change to the main benchmark's checks changes
nothing here.

A check looks at the files before and after the step, the calls the model
made, or its reply. Checks describe properties, not exact text, because a
note can be worded several ways and still be right.

Matching is forgiving about case, accents, spacing and commas in numbers. A
plain word matches inside a longer word ("egg" matches "eggs"), and a plural
matches its singular ("allergy" matches "allergies"). "$59" and "59 dollars"
are the same, and so are "2026-08-26", "August 26" and "Aug 26". A key of
several words still matches when the words around its core are changed. A
token that starts and ends with a digit must stand alone ("45" does not match
"145", and "Mar 3" does not match "Mar 31").

In a `has` list, a string must be present, and a list of strings means any
one of them will do:

    {"type": "reply", "has": ["dentist", ["2026-11-27", "November 27", "Nov 27"]]}

A check that looks inside files takes `file`, the exact name, or `file_re`, a
pattern the whole name must match. `file_re` is for a file the model named
itself: "(food|meals?)\\.md" is the food file whichever of those it chose.
With neither, the check looks at every file.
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


def _scope(files: dict[str, str], name: str | None, pattern: str | None = None) -> dict[str, str]:
    """The files a check looks at: the one named, or every file whose whole
    name matches `pattern`, or all of them."""
    if name:
        return {name: files[name]} if name in files else {}
    if pattern:
        return {n: text for n, text in files.items() if re.fullmatch(pattern, n)}
    return files


def _new_lines(before: dict[str, str], after: dict[str, str], name: str | None,
               pattern: str | None = None) -> list[str]:
    """Lines that are in a file now and were not there before."""
    out: list[str] = []
    for fname, text in _scope(after, name, pattern).items():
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
    lines = _new_lines(r.before, r.after, c.get("file"), c.get("file_re"))
    return _in_range(sum(matches(ln, c) for ln in lines), c)


def line(r: StepRecord, c: dict) -> bool:
    """Some line in the file (old or new) matches. With max 0, no line may."""
    n = sum(matches(ln, c) for text in _scope(r.after, c.get("file"), c.get("file_re")).values()
            for ln in _lines(text))
    return _in_range(n, c)


def in_section(r: StepRecord, c: dict) -> bool:
    """Some line under the matching heading matches."""
    n = 0
    for text in _scope(r.after, c.get("file"), c.get("file_re")).values():
        section = _section(_lines(text), c["heading"], c.get("style", "hash"))
        if section is not None:
            n += sum(matches(ln, c) for ln in section)
    return _in_range(n, c)


def section_exists(r: StepRecord, c: dict) -> bool:
    """A heading matching `heading` exists (or, with max 0, does not)."""
    style = c.get("style", "hash")
    n = sum(1 for text in _scope(r.after, c.get("file"), c.get("file_re")).values()
            for ln in _lines(text) if _is_head(ln, style) and has(ln, c["heading"]))
    return _in_range(n, c)


def empty_section(r: StepRecord, c: dict) -> bool:
    """A heading of the requested depth exists and has no text or subheadings under it."""
    lines = _lines(r.after.get(c["file"], ""))
    level = c["level"]
    for i, line_text in enumerate(lines):
        if _heading_level(line_text) != level or not has(line_text, c["heading"]):
            continue
        for following in lines[i + 1:]:
            if following.strip():
                return 0 < _heading_level(following) <= level
        return True
    return False


def checked(r: StepRecord, c: dict) -> bool:
    """A checklist line for the item is ticked (state true) or not (false).

    When no file is named, the model laid the file out itself and may have
    used a plain list. There, an item on a list line with no box at all
    counts as not ticked."""
    want = c.get("state", True)
    own_layout = not c.get("file")
    found = False
    for text in _scope(r.after, c.get("file"), c.get("file_re")).values():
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
    name = c.get("file") or next(iter(sorted(_scope(r.after, None, c.get("file_re")))), "")
    lines = _lines(r.after.get(name, ""))
    last = -1
    for token in c["sequence"]:
        hit = next((i for i, ln in enumerate(lines) if has(ln, [token])), None)
        if hit is None or hit <= last:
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
    if c.get("file"):
        names = [c["file"]]
    elif c.get("file_re"):
        names = sorted(_scope(r.after, None, c["file_re"]))
    else:
        names = sorted(set(r.after) - set(r.before))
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


# ---- files the model names and lays out itself ---------------------------------------

_MARKER = re.compile(r"^\s*(?:[-*+•]\s+(?:\[[ xX]\]\s*)?|\d+[.)]\s+)")
_RULER = re.compile(r"^\s*\|?\s*:?-+:?\s*(?:\|\s*:?-+:?\s*)*\|?\s*$")

_NUMBER_WORDS = {"a": 1, "an": 1, "one": 1, "once": 1, "two": 2, "twice": 2, "couple": 2, "three": 3, "four": 4,
                 "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "eleven": 11, "twelve": 12,
                 "dozen": 12, "fifteen": 15, "twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60,
                 "ninety": 90, "hundred": 100, "half": 0.5}
# Words that say nothing about where a line came from: small words, the
# names of months and weekdays, and the units a note is usually given in.
_FILLER = {_stem(w) for w in (
    "a an the and or of with at in on to for from by my me i is was are were had have has did do does some it its "
    "this that then than as so but not no yes am pm today yesterday tomorrow tonight morning afternoon evening "
    "night noon january february march april may june july august september october november december jan feb "
    "mar apr jun jul aug sep sept oct nov dec monday tuesday wednesday thursday friday saturday sunday mon tue "
    "tues wed thu thur thurs fri sat sun cal calories min mins minutes hr hrs hours lb lbs dollars md").split()}


def _cells(line: str) -> list[str]:
    return [cell.strip() for cell in line.strip().strip("|").split("|")]


def _is_row(line: str) -> bool:
    s = line.strip()
    return len(s) > 1 and s.startswith("|") and s.endswith("|")


def _is_ruler(line: str) -> bool:
    return "-" in line and _RULER.match(line) is not None


def content_lines(text: str, strict: bool = False) -> list[str]:
    """The lines of a file that hold something of the user's: every line but
    the title, the description under it, blank lines, headings, and the row
    of column names and the ruler of a table. With `strict`, only the title,
    the description and blank lines are set aside, so a heading or an empty
    table counts as content too."""
    lines = _lines(text)
    start = 0
    if lines and lines[0].startswith("# "):
        start = 1
        at = 1 if len(lines) > 1 and lines[1].strip() else 2     # a blank line before the description is let pass
        if at < len(lines) and lines[at].strip() and not _heading_level(lines[at]) \
                and not _MARKER.match(lines[at]) and not _is_row(lines[at]):
            start = at + 1
    out = []
    for i in range(start, len(lines)):
        ln = lines[i]
        if not ln.strip():
            continue
        scaffold = (_heading_level(ln) > 0 or _is_ruler(ln)
                    or (_is_row(ln) and i + 1 < len(lines) and _is_ruler(lines[i + 1])))
        if scaffold and not strict:
            continue
        out.append(ln)
    return out


def _fresh_content(r: StepRecord, name: str, text: str, strict: bool = False) -> list[str]:
    """The content lines of a file that were not in it before the step."""
    old = Counter(_lines(r.before.get(name, "")))
    out = []
    for ln in content_lines(text, strict):
        if old[ln] > 0:
            old[ln] -= 1
        else:
            out.append(ln)
    return out


def named(r: StepRecord, c: dict) -> bool:
    """How many files have a name that matches `re` from end to end. With
    `new`, only files made in this step are looked at. With `others`, the
    count is of the files whose name does not match."""
    names = set(r.after) - set(r.before) if c.get("new") else set(r.after)
    hits = sum(1 for n in names if (re.fullmatch(c["re"], n) is not None) != bool(c.get("others")))
    return _in_range(hits, c)


def entries(r: StepRecord, c: dict) -> bool:
    """How many content lines the file holds (see content_lines). With `new`,
    only those added in this step count. When a file is asked for and is not
    there, the check fails, so "the new file is empty" cannot pass for a file
    that was never made."""
    files = _scope(r.after, c.get("file"), c.get("file_re"))
    if not files and (c.get("file") or c.get("file_re")):
        return False
    strict = bool(c.get("strict"))
    n = sum(len(_fresh_content(r, name, text, strict) if c.get("new") else content_lines(text, strict))
            for name, text in files.items())
    return _in_range(n, c, default_min=0)


def _tokens(text: str) -> tuple[list[str], list[float]]:
    """The words of a text, each folded by _stem, and its numbers. ":00" is
    dropped first, so "4pm" and "4:00 PM" give the same number."""
    text = re.sub(r":00\b", "", norm(text))
    return ([_stem(w) for w in re.findall(r"[a-z][a-z']*", text)],
            [float(n) for n in re.findall(r"\d+(?:\.\d+)?", text)])


def grounded(r: StepRecord, c: dict) -> bool:
    """Every content line added in this step comes from what the user said.

    `source` is the text the lines may draw on, and `allow` lists further
    words, numbers and dates that are fair to write (today's date, the
    spelling of a word the user mistyped). A line fails when it holds a
    number that neither of them gives, or when fewer than `share` of its
    words and numbers (half, unless said otherwise) come from them. Small
    words, units, and the names of months and weekdays are not counted
    either way. A step that added no line passes, so this is a guard."""
    base = c.get("source", "") + " " + " ".join(c.get("allow", []))
    words, numbers = _tokens(base)
    ok_words = set(words)
    ok_numbers = set(numbers) | {float(_NUMBER_WORDS[w]) for w in re.findall(r"[a-z]+", norm(base))
                                 if w in _NUMBER_WORDS}
    share = c.get("share", 0.5)
    for name, text in _scope(r.after, c.get("file"), c.get("file_re")).items():
        for ln in _fresh_content(r, name, text):
            found, figures = _tokens(_MARKER.sub("", ln, count=1))
            found = [w for w in found if w not in _FILLER]
            if any(n not in ok_numbers for n in figures):
                return False
            total = len(found) + len(figures)
            if total and (sum(w in ok_words for w in found) + len(figures)) / total < share:
                return False
    return True


def table_ok(r: StepRecord, c: dict) -> bool:
    """The file holds a table that a Markdown reader will draw: a row of
    column names, a ruler under it with as many cells, and at least `min`
    rows of that width below it (one, unless said otherwise). `cols` is the
    least number of columns, two unless said otherwise."""
    need = c.get("min", 1)
    for text in _scope(r.after, c.get("file"), c.get("file_re")).values():
        lines = _lines(text)
        for i in range(len(lines) - 1):
            if not (_is_row(lines[i]) and "|" in lines[i + 1] and _is_ruler(lines[i + 1])):
                continue
            width = len(_cells(lines[i]))
            if width < c.get("cols", 2) or len(_cells(lines[i + 1])) != width:
                continue
            rows = 0
            for ln in lines[i + 2:]:
                if not _is_row(ln):
                    break
                if len(_cells(ln)) != width:
                    rows = -1
                    break
                rows += 1
            if rows >= need:
                return True
    return False


CHECKS = {
    "any": any_of, "empty_section": empty_section,
    "no_writes": no_writes, "untouched": untouched, "kept": kept,
    "new_line": new_line, "line": line, "in_section": in_section,
    "section_exists": section_exists, "checked": checked, "order": order,
    "file_exists": file_exists, "file_absent": file_absent,
    "new_files": new_files, "header_ok": header_ok,
    "reply": reply, "reply_question": reply_question, "reply_words": reply_words,
    "reply_bullets": reply_bullets, "calls": calls, "not_capped": not_capped,
    "asked": asked, "used": used, "reply_files": reply_files, "carried": carried,
    "named": named, "entries": entries, "grounded": grounded, "table_ok": table_ok,
}


def evaluate(record: StepRecord, check: dict) -> bool:
    kind = check["type"]
    if kind not in CHECKS:
        raise ValueError(f"unknown check type: {kind}")
    if check.get("from_start") and record.start is not None:
        record = StepRecord(record.start, record.after, record.calls, record.reply, record.capped,
                            record.start, record.asked)
    return bool(CHECKS[kind](record, check))
