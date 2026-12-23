"""Mark's conversation format.

Five tags. A turn starts with a turn tag and ends where the next one starts;
there is no end tag. An assistant turn is thinking, then one call or one echo.

    <|harness|>Files: ...
    <|user|>Tue 2026-11-24 9:12 AM
    Sam's birthday is March 3, by the way.
    <|assistant|>A birthday is worth keeping. I need to find Sam.
    <|call|>search Sam
    <|harness|>people.md
    12: ## Sam
    <|assistant|>The birthday is saved.
    <|echo|>Noted.
    <|user|>
"""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime

from .datetool import format_datetime

USER = "<|user|>"
ASSISTANT = "<|assistant|>"
HARNESS = "<|harness|>"
CALL = "<|call|>"
ECHO = "<|echo|>"

TURN_TAGS = (USER, ASSISTANT, HARNESS)
ALL_TAGS = (USER, ASSISTANT, HARNESS, CALL, ECHO)


def final_reply_index(transcript: str) -> int:
    """Return the global assistant-turn index of a closed transcript's final echo."""
    _, role, tail = transcript.rpartition(ASSISTANT)
    payload = tail.removesuffix(USER)
    if (not role or not tail.endswith(USER) or payload.count(ECHO) != 1
            or any(tag in payload for tag in (CALL, HARNESS, USER))):
        raise ValueError("Expected a final assistant reply closed by the user tag")
    return transcript.count(ASSISTANT) - 1

# Verbatim opening of the December 2 training format, used to serve checkpoints trained with it.
TOOL_NOTE = """Tools. Each turn, think, then make one call or reply to the user. A call is the tool's name, then a file and any numbers. Text to write goes on the lines after the call.
read FILE shows a file with its lines numbered. read FILE 12-17 shows only those lines.
search TEXT finds text in every file and shows each match with the lines around it.
make FILE creates a file from the lines that follow.
append FILE adds the lines that follow at the end of a file.
insert FILE 14 adds the lines that follow after line 14. Line 0 is the top.
replace FILE 12-17 puts the lines that follow in place of lines 12 to 17. With no lines, it removes them.
write FILE replaces the whole file with the lines that follow.
rename OLD NEW gives a file a new name. delete FILE removes a file.
calc 6 + 7 + 32 does arithmetic.
date works out dates: date today + 3 weeks, date today last Tue, date today to 2027-03-03.
A line can be changed only after a read or a search has shown it."""


def without_tool_note(transcript: str) -> str:
    """Remove the old opening from a saved training transcript, preserving the file list and later turns."""
    prefix = HARNESS + TOOL_NOTE + "\n"
    if transcript.startswith(prefix + HARNESS + "Files:"):
        return transcript[len(prefix):]
    return transcript


def plain(text: str) -> str:
    """Text that comes from outside the model, with any of Mark's tags broken up: <| call |> for the call tag.
    A tag written in a user's message or in a file is then plain text to the model, and cannot pass for a turn."""
    for tag in ALL_TAGS:
        if tag in text:
            text = text.replace(tag, f"{tag[:2]} {tag[2:-2]} {tag[-2:]}")
    return text


def timestamp(dt: datetime) -> str:
    """The stamp the harness puts on a user message: Tue 2026-11-24 9:12 AM."""
    return format_datetime(dt)


@dataclass
class Turn:
    role: str                   # "harness", "user" or "assistant"
    text: str = ""              # harness or user content, or the echoed reply
    thinking: str = ""          # assistant turns only
    call: str | None = None     # the call line, for an assistant turn that calls
    body: str | None = None     # text to write, on the lines after the call

    @property
    def is_call(self) -> bool:
        return self.role == "assistant" and self.call is not None


def render_turn(turn: Turn) -> str:
    if turn.role == "harness":
        return HARNESS + turn.text
    if turn.role == "user":
        return USER + turn.text
    head = ASSISTANT + turn.thinking
    if turn.thinking:
        head += "\n"
    if turn.is_call:
        out = head + CALL + turn.call
        if turn.body:
            out += "\n" + turn.body
        return out
    return head + ECHO + turn.text


def render(turns: list[Turn], close: bool = True) -> str:
    """A whole conversation in Mark's format.

    With close=True the text ends on a turn tag, so the last assistant reply
    shows where a turn stops. A reply is followed by <|user|> and a call by
    <|harness|>.
    """
    parts = [render_turn(t) for t in turns]
    if close and turns:
        parts.append(HARNESS if turns[-1].is_call else USER)
    return "\n".join(parts)


def parse_assistant(text: str) -> Turn:
    """Read one assistant turn as a model wrote it (the text after
    <|assistant|>, up to the tag that ends the turn)."""
    for tag in TURN_TAGS:
        cut = text.find(tag)
        if cut != -1:
            text = text[:cut]
    call_at = text.find(CALL)
    echo_at = text.find(ECHO)
    if call_at != -1 and (echo_at == -1 or call_at < echo_at):
        thinking = text[:call_at].strip("\n")
        rest = text[call_at + len(CALL):]
        if echo_at != -1:
            rest = rest[: echo_at - call_at - len(CALL)]
        rest = rest.strip("\n")
        line, _, body = rest.partition("\n")
        return Turn("assistant", thinking=thinking, call=line.strip(), body=body or None)
    if echo_at != -1:
        return Turn("assistant", thinking=text[:echo_at].strip("\n"),
                    text=text[echo_at + len(ECHO):].strip("\n"))
    # No call and no echo: treat everything as the reply.
    return Turn("assistant", text=text.strip("\n"))
