"""Mark's tools: read, search, make, write, append, insert, replace, rename,
delete, calc and date.

A call is one line naming the tool, the file and any numbers. Text to write
goes on the lines after it. Every result and every error is plain text, and
the wording is fixed, so a model sees the same messages in training as when
running.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import datetime
from typing import Callable

from . import calc as calc_mod
from . import datetool
from . import meaning
from .search import search_hits
from .store import FileStore, MarkFile, split_lines, valid_name

READ_CAP = 200     # a read shows at most this many lines
SEARCH_CAP = 20    # a search shows at most this many hits
SEARCH_PAD = 5     # lines shown before and after each hit
SEARCH_JOIN = 3    # a gap of this many lines or fewer between two runs is shown instead of "..."

_RANGE_RE = re.compile(r"^(\d+)-(\d+)$")

BAD_NAME = "File names use lowercase letters, digits and hyphens, and end in .md."
BAD_RANGE = "Write the lines as two numbers, such as 12-17."
BAD_LINE = "Write the line as one number, such as 14."


@dataclass
class ToolResult:
    text: str
    ok: bool
    tool: str
    set_changed: bool = False   # a file was made, renamed or deleted
    wrote: bool = False         # the contents of the store changed


def count_lines(n: int) -> str:
    return "1 line" if n == 1 else f"{n} lines"


def numbered(pairs) -> str:
    return "\n".join(f"{n}: {text}" if text else f"{n}:" for n, text in pairs)


class Tools:
    NAMES = ("read", "search", "find", "make", "write", "append", "insert", "replace",
             "rename", "delete", "calc", "date")

    def __init__(self, store: FileStore, clock: Callable[[], datetime]):
        self.store = store
        self.clock = clock
        self.missed: dict[tuple[str, ...], int] = {}      # how often each search found nothing since the last message or edit

    # ---- entry point ---------------------------------------------------

    def run(self, call_line: str, body: str | None = None) -> ToolResult:
        line = (call_line or "").strip()
        if not line:
            return ToolResult("A call needs a tool name.", False, "")
        parts = line.split(None, 1)
        tool = parts[0]
        rest = parts[1].strip() if len(parts) > 1 else ""
        if tool not in self.NAMES:
            return ToolResult(f"There is no tool named {tool}.", False, tool)
        result = getattr(self, "_t_" + tool)(rest, body)
        if result.wrote or result.set_changed:
            self.missed.clear()
        return result

    # ---- helpers ---------------------------------------------------------

    @staticmethod
    def _err(tool: str, text: str) -> ToolResult:
        return ToolResult(text, False, tool)

    def _existing(self, tool: str, name: str) -> tuple[MarkFile | None, ToolResult | None]:
        if not self.store.exists(name):
            return None, self._err(tool, f"There is no file named {name}.")
        return self.store.get(name), None

    @staticmethod
    def _body_lines(body: str | None) -> list[str]:
        return split_lines(body) if body else []

    @staticmethod
    def _no_line(name: str, f: MarkFile, k: int) -> str:
        if not f.lines:
            return f"{name} is empty, so there is no line {k}."
        return f"{name} has {count_lines(len(f.lines))}, so there is no line {k}."

    # ---- read and search -------------------------------------------------

    def _t_read(self, rest: str, body: str | None) -> ToolResult:
        args = rest.split()
        if not args:
            return self._err("read", "read needs a file name.")
        if len(args) > 2:
            return self._err("read", BAD_RANGE)
        name = args[0]
        f, err = self._existing("read", name)
        if err:
            return err
        total = len(f.lines)
        if len(args) == 2:
            m = _RANGE_RE.match(args[1])
            if not m:
                return self._err("read", BAD_RANGE)
            start, end = int(m[1]), int(m[2])
            if start > end:
                return self._err("read", "The first line number cannot be larger than the second.")
            if start < 1 or start > total:
                return self._err("read", self._no_line(name, f, start))
            end = min(end, total)
        else:
            if total == 0:
                f.changed_outside = False
                return ToolResult(f"{name} is empty.", True, "read")
            start, end = 1, total
        shown_end = min(end, start + READ_CAP - 1)
        f.seen.update(range(start, shown_end + 1))
        f.changed_outside = False
        text = numbered((i, f.lines[i - 1]) for i in range(start, shown_end + 1))
        if shown_end < end:
            text += f"\nShowing lines {start} to {shown_end} of {total}."
        return ToolResult(text, True, "read")

    def _t_search(self, rest: str, body: str | None) -> ToolResult:
        names = self.store.names()
        query = rest
        if rest.split(maxsplit=1)[:1] == ["--in"]:
            parts = rest.split(maxsplit=2)
            if len(parts) != 3:
                return self._err("search", "Use search --in a.md,b.md TEXT.")
            selected = parts[1].split(",")
            for name in selected:
                if not self.store.exists(name):
                    return self._err("search", f"There is no file named {name}.")
            names = sorted(set(selected))
            query = parts[2]
        if not query:
            return self._err("search", "search needs some text to look for.")
        hits, related = search_hits({n: self.store.get(n).lines for n in names}, query)
        if not hits:
            coverage = f" in {', '.join(names)}" if len(names) < len(self.store.names()) else ""
            key = (query.casefold(), *names)
            times = self.missed.get(key, 0)
            self.missed[key] = times + 1
            again = ("", " You already searched for that.", " You already searched for that. Reply to the user now.")[min(times, 2)]
            return ToolResult(f'No matches for "{query}"{coverage}.{again}', True, "search")

        by_file: dict[str, list[int]] = {}
        for name, i in hits[:SEARCH_CAP]:
            by_file.setdefault(name, []).append(i)

        out = [f'Related word matches for "{query}":'] if related else []
        for name, numbers in by_file.items():
            f = self.store.get(name)
            total = len(f.lines)
            windows: list[list[int]] = []
            for i in numbers:
                start, end = max(1, i - SEARCH_PAD), min(total, i + SEARCH_PAD)
                if windows and start <= windows[-1][1] + 1 + SEARCH_JOIN:
                    windows[-1][1] = max(windows[-1][1], end)
                else:
                    windows.append([start, end])
            out.append(name)
            for k, (start, end) in enumerate(windows):
                if k:
                    out.append("...")
                out.append(numbered((j, f.lines[j - 1]) for j in range(start, end + 1)))
                f.seen.update(range(start, end + 1))
            f.changed_outside = False
        if len(hits) > SEARCH_CAP:
            out.append(f"Showing the first {SEARCH_CAP} of {len(hits)} matches.")
        return ToolResult("\n".join(out), True, "search")

    def _t_find(self, rest: str, body: str | None) -> ToolResult:
        """Lines whose meaning is closest to a phrase: the step after a search that found nothing."""
        phrase = rest.strip()
        if not phrase:
            return self._err("find", "find needs a phrase, such as find what I pay each month for the flat.")
        embed = meaning.embedder()
        if embed is None:
            return self._err("find", "find is not available here.")
        names = self.store.names()
        hits = meaning.find_hits({n: self.store.get(n).lines for n in names}, phrase, embed)
        if not hits:
            key = ("find", phrase.casefold())
            times = self.missed.get(key, 0)
            self.missed[key] = times + 1
            again = ("", " You already looked for that.", " You already looked for that. Reply to the user now.")[min(times, 2)]
            return ToolResult(f'Nothing close in meaning to "{phrase}".{again}', True, "find")
        order: list[str] = []
        for name, _, _ in hits:
            if name not in order:
                order.append(name)
        out = [f'Lines close in meaning to "{phrase}":']
        for name in order:
            f = self.store.get(name)
            numbers = sorted(i for n, i, _ in hits if n == name)
            out.append(name)
            out.append(numbered((i, f.lines[i - 1]) for i in numbers))
            f.seen.update(numbers)
            f.changed_outside = False
        return ToolResult("\n".join(out), True, "find")

    # ---- make and write --------------------------------------------------

    def _t_make(self, rest: str, body: str | None) -> ToolResult:
        args = rest.split()
        if len(args) != 1:
            return self._err("make", "make needs one file name.")
        name = args[0]
        if not valid_name(name):
            return self._err("make", BAD_NAME)
        if self.store.exists(name):
            return self._err("make", f"{name} already exists.")
        lines = self._body_lines(body)
        f = self.store.create(name, lines)
        f.seen = set(range(1, len(lines) + 1))
        return ToolResult(f"Made {name}.", True, "make", set_changed=True, wrote=True)

    def _t_write(self, rest: str, body: str | None) -> ToolResult:
        args = rest.split()
        if len(args) != 1:
            return self._err("write", "write needs one file name.")
        name = args[0]
        f, err = self._existing("write", name)
        if err:
            return err
        f.lines = self._body_lines(body)
        f.seen = set(range(1, len(f.lines) + 1))
        f.changed_outside = False
        return ToolResult(f"Wrote {name}. It now has {count_lines(len(f.lines))}.",
                          True, "write", wrote=True)

    # ---- append, insert, replace -----------------------------------------

    def _t_append(self, rest: str, body: str | None) -> ToolResult:
        args = rest.split()
        if len(args) != 1:
            return self._err("append", "append needs one file name.")
        name = args[0]
        f, err = self._existing("append", name)
        if err:
            return err
        new = self._body_lines(body)
        if not new:
            return self._err("append", "append needs text on the lines after the call.")
        first = len(f.lines) + 1
        f.lines.extend(new)
        added = range(first, first + len(new))
        f.seen.update(added)
        return ToolResult(numbered((i, f.lines[i - 1]) for i in added), True, "append", wrote=True)

    def _t_insert(self, rest: str, body: str | None) -> ToolResult:
        args = rest.split()
        if len(args) != 2:
            return self._err("insert", "insert needs a file name and a line number.")
        name = args[0]
        f, err = self._existing("insert", name)
        if err:
            return err
        if not args[1].isdigit():
            return self._err("insert", BAD_LINE)
        after = int(args[1])
        if after > len(f.lines):
            return self._err("insert", self._no_line(name, f, after))
        new = self._body_lines(body)
        if not new:
            return self._err("insert", "insert needs text on the lines after the call.")
        if after >= 1 and after not in f.seen:
            if f.changed_outside:
                return self._err("insert", f"{name} changed since you last read it. Read it again.")
            return self._err("insert", f"Read line {after} of {name} before inserting after it.")
        f.lines[after:after] = new
        added = range(after + 1, after + 1 + len(new))
        f.seen = {n for n in f.seen if n <= after} | set(added)
        return ToolResult(numbered((i, f.lines[i - 1]) for i in added), True, "insert", wrote=True)

    def _t_replace(self, rest: str, body: str | None) -> ToolResult:
        args = rest.split()
        if len(args) != 2:
            return self._err("replace", "replace needs a file name and two line numbers.")
        name = args[0]
        f, err = self._existing("replace", name)
        if err:
            return err
        m = _RANGE_RE.match(args[1])
        if not m:
            return self._err("replace", BAD_RANGE)
        start, end = int(m[1]), int(m[2])
        if start > end:
            return self._err("replace", "The first line number cannot be larger than the second.")
        if start < 1:
            return self._err("replace", self._no_line(name, f, start))
        if end > len(f.lines):
            return self._err("replace", self._no_line(name, f, end))
        if any(n not in f.seen for n in range(start, end + 1)):
            if f.changed_outside:
                return self._err("replace", f"{name} changed since you last read it. Read it again.")
            if start == end:
                return self._err("replace", f"Read line {start} of {name} before changing it.")
            return self._err("replace", f"Read lines {start}-{end} of {name} before changing them.")
        new = self._body_lines(body)
        f.lines[start - 1:end] = new
        added = range(start, start + len(new))
        f.seen = {n for n in f.seen if n < start} | set(added)
        if new:
            text = numbered((i, f.lines[i - 1]) for i in added)
        elif start == end:
            text = f"Removed line {start} of {name}. It now has {count_lines(len(f.lines))}."
        else:
            text = f"Removed lines {start}-{end} of {name}. It now has {count_lines(len(f.lines))}."
        return ToolResult(text, True, "replace", wrote=True)

    # ---- rename and delete -----------------------------------------------

    def _t_rename(self, rest: str, body: str | None) -> ToolResult:
        args = rest.split()
        if len(args) != 2:
            return self._err("rename", "rename needs the old file name and the new one.")
        old, new = args
        _, err = self._existing("rename", old)
        if err:
            return err
        if not valid_name(new):
            return self._err("rename", BAD_NAME)
        if self.store.exists(new):
            return self._err("rename", f"{new} already exists.")
        self.store.rename(old, new)
        return ToolResult(f"Renamed {old} to {new}.", True, "rename", set_changed=True, wrote=True)

    def _t_delete(self, rest: str, body: str | None) -> ToolResult:
        args = rest.split()
        if len(args) != 1:
            return self._err("delete", "delete needs one file name.")
        name = args[0]
        _, err = self._existing("delete", name)
        if err:
            return err
        self.store.remove(name)
        return ToolResult(f"Deleted {name}.", True, "delete", set_changed=True, wrote=True)

    # ---- calc and date -----------------------------------------------------

    def _t_calc(self, rest: str, body: str | None) -> ToolResult:
        try:
            return ToolResult(calc_mod.evaluate(rest), True, "calc")
        except calc_mod.CalcError as e:
            return self._err("calc", str(e))

    def _t_date(self, rest: str, body: str | None) -> ToolResult:
        try:
            return ToolResult(datetool.evaluate(rest, self.clock()), True, "date")
        except datetool.DateError as e:
            return self._err("date", str(e))
