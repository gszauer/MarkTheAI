"""A flat set of markdown files, addressed by line number.

The store knows nothing about what a file means. It holds lines, and it
remembers which lines the model has been shown since they last changed, so
that the tools can refuse an edit that points at lines the model has not seen.
"""

from __future__ import annotations

import re

NAME_RE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*\.md$")


def valid_name(name: str) -> bool:
    """Lowercase letters, digits and hyphens, ending in .md, with no spaces."""
    return bool(NAME_RE.match(name))


def split_lines(text: str) -> list[str]:
    """Turn file text into lines. One trailing newline is not a line."""
    if text == "":
        return []
    if text.endswith("\n"):
        text = text[:-1]
    return text.split("\n")


class MarkFile:
    """One file: its lines, and what the model has seen of it."""

    __slots__ = ("lines", "seen", "changed_outside")

    def __init__(self, lines: list[str]):
        self.lines: list[str] = list(lines)
        # Line numbers (1-based) shown to the model since they last changed.
        self.seen: set[int] = set()
        # True when someone other than the model changed the file and the
        # model has not looked at it since.
        self.changed_outside: bool = False


class FileStore:
    def __init__(self, files: dict[str, str] | None = None):
        self._files: dict[str, MarkFile] = {}
        for name, text in (files or {}).items():
            self._files[name] = MarkFile(split_lines(text))

    # ---- reading -----------------------------------------------------

    def names(self) -> list[str]:
        return sorted(self._files)

    def exists(self, name: str) -> bool:
        return name in self._files

    def get(self, name: str) -> MarkFile:
        return self._files[name]

    def lines(self, name: str) -> list[str]:
        return list(self._files[name].lines)

    def text(self, name: str) -> str:
        return "\n".join(self._files[name].lines)

    def snapshot(self) -> dict[str, str]:
        """The whole store as {name: text}, for comparing before and after."""
        return {name: "\n".join(f.lines) for name, f in sorted(self._files.items())}

    # ---- changes made through the tools --------------------------------

    def create(self, name: str, lines: list[str]) -> MarkFile:
        f = MarkFile(lines)
        self._files[name] = f
        return f

    def remove(self, name: str) -> None:
        del self._files[name]

    def rename(self, old: str, new: str) -> None:
        self._files[new] = self._files.pop(old)

    # ---- changes made from outside (a person editing by hand) ---------

    def outside_write(self, name: str, text: str) -> None:
        f = MarkFile(split_lines(text))
        f.changed_outside = True
        self._files[name] = f

    def outside_delete(self, name: str) -> None:
        self._files.pop(name, None)
