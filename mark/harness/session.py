"""One conversation: the files, the clock, the call loop and the transcript.

The session is the same for every model. An adapter decides what the model
does next; the session carries it out and records everything in Mark's format.
"""

from __future__ import annotations

from datetime import datetime

from .format import TOOL_NOTE, Turn, plain, render, timestamp
from .store import FileStore
from .tools import ToolResult, Tools, count_lines

CALL_CAP = 20   # calls allowed per user message or kick

LAST_CALL = "That was the last call allowed for this message. Reply to the user now."
# Every assistant turn starts with a thought, as all of Mark's training data does. A turn that Mark did not write himself
# still gets one: an answer that a benchmark supplies as earlier conversation, and the empty reply that closes a step
# Mark could not finish. These are fixed sentences; nothing that builds training data uses them.
SUPPLIED_REPLY_THOUGHT = "I have what I need, so I'll reply."
CUT_SHORT_THOUGHT = "I'll stop here and reply."
SUPPLIED_CALL_THOUGHT = "I'll take this step first."
NO_MORE_CALLS = "No more calls are allowed for this message. Reply to the user now."


class Session:
    def __init__(self, files: dict[str, str] | None, now: datetime, tool_note: bool = False):
        """Older checkpoints trained with tool_note receive a description of the tools before the file list."""
        self.store = FileStore(files)
        self.now = now
        self.tool_note = tool_note
        self.tools = Tools(self.store, lambda: self.now)
        self.turns: list[Turn] = []
        self.calls_this_message = 0
        self.capped = False                 # the model tried to call past the cap
        self.results: list[ToolResult] = []  # every call's result, in order

    # ---- the file list -----------------------------------------------------

    def file_list(self) -> str:
        names = self.store.names()
        if not names:
            return "Files: none"
        rows = ["Files:"]
        for name in names:
            lines = self.store.lines(name)
            row = f"{name} ({count_lines(len(lines))})"
            if lines and lines[0].startswith("# "):
                title = lines[0][2:].strip().rstrip(".")
                desc = lines[1].strip() if len(lines) > 1 else ""
                if title and desc:
                    row += f": {title}. {desc}"
                elif title:
                    row += f": {title}."
            rows.append(row)
        return plain("\n".join(rows))

    # ---- turns that come from outside the model ---------------------------

    def open(self) -> str:
        """Start the conversation: the tool description if this conversation has one, then the file list."""
        if self.tool_note:
            self.turns.append(Turn("harness", TOOL_NOTE))
        text = self.file_list()
        self.turns.append(Turn("harness", text))
        return text

    def user(self, message: str, when: datetime | None = None) -> str:
        """A user message, stamped with the date and time."""
        if when is not None:
            self.now = when
        text = f"{timestamp(self.now)}\n{plain(message)}"
        self.turns.append(Turn("user", text))
        self.calls_this_message = 0
        self.tools.missed.clear()
        return text

    def kick(self, instruction: str, when: datetime | None = None) -> str:
        """A scheduled prompt from the harness: a time and one instruction."""
        if when is not None:
            self.now = when
        text = f"{timestamp(self.now)}\n{plain(instruction)}"
        self.turns.append(Turn("harness", text))
        self.calls_this_message = 0
        return text

    def note(self, text: str) -> str:
        """Any other harness turn, such as a recap handed to a new conversation."""
        text = plain(text)
        self.turns.append(Turn("harness", text))
        return text

    def outside_write(self, name: str, text: str) -> None:
        """Someone edited a file by hand. If that changes the set of files,
        the model gets a fresh list."""
        existed = self.store.exists(name)
        self.store.outside_write(name, text)
        if not existed:
            self.turns.append(Turn("harness", self.file_list()))

    def outside_delete(self, name: str) -> None:
        if self.store.exists(name):
            self.store.outside_delete(name)
            self.turns.append(Turn("harness", self.file_list()))

    # ---- turns the model takes --------------------------------------------

    def call(self, thinking: str, call_line: str, body: str | None = None) -> str:
        """The model calls a tool. Returns the text of the harness turn that
        answers it."""
        self.turns.append(Turn("assistant", thinking=thinking, call=call_line, body=body))
        if self.calls_this_message >= CALL_CAP:
            self.capped = True
            text = NO_MORE_CALLS
            self.results.append(ToolResult(text, False, call_line.split(None, 1)[0] if call_line.strip() else ""))
        else:
            result = self.tools.run(call_line, body)
            self.results.append(result)
            self.calls_this_message += 1
            text = plain(result.text)                # what a tool shows of a file is text from outside too
            if result.set_changed:
                text += "\n" + self.file_list()
            if self.calls_this_message == CALL_CAP:
                text += "\n" + LAST_CALL
        self.turns.append(Turn("harness", text))
        return text

    def echo(self, thinking: str, reply: str) -> None:
        """The model replies to the user. This ends the loop."""
        self.turns.append(Turn("assistant", thinking=thinking, text=reply))

    # ---- output ------------------------------------------------------------

    def transcript(self, close: bool = True) -> str:
        return render(self.turns, close=close)
