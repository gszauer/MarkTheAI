"""What every adapter has to do.

The harness core is the same for every model. An adapter sits between the
core and one kind of model, and translates in both directions: it turns the
file list, messages and tool results into whatever the model expects, and
turns the model's thinking, tool calls and reply back into Mark's format.
"""

from __future__ import annotations

from dataclasses import dataclass, field


@dataclass
class Action:
    """One assistant turn: thinking, then a call or a reply."""
    kind: str                   # "call" or "echo"
    thinking: str = ""
    call: str = ""              # the call line, such as "insert people.md 14"
    body: str | None = None     # text to write, for a call
    text: str = ""              # the reply, for an echo


@dataclass
class Usage:
    requests: int = 0
    input_tokens: int = 0
    cached_tokens: int = 0          # input tokens read back from a cache
    output_tokens: int = 0
    reasoning_tokens: int = 0
    cache_write_tokens: int = 0     # input tokens written to a cache, where that is billed apart

    def add(self, other: "Usage") -> None:
        self.requests += other.requests
        self.input_tokens += other.input_tokens
        self.cached_tokens += other.cached_tokens
        self.output_tokens += other.output_tokens
        self.reasoning_tokens += other.reasoning_tokens
        self.cache_write_tokens += other.cache_write_tokens

    def as_dict(self) -> dict:
        return dict(self.__dict__)


class AdapterError(Exception):
    """The model could not be reached or gave something unusable."""


class Adapter:
    """One conversation with one model. A new adapter is made for every test."""

    name = "adapter"
    tool_note = False       # Some older native checkpoints expect a tool description before the file list.

    def __init__(self):
        self.usage = Usage()

    def start(self, opening: str, test: dict) -> None:
        """The conversation opens. `opening` is the first harness turn (the
        file list)."""
        raise NotImplementedError

    def message(self, kind: str, text: str, step_index: int) -> Action:
        """A new message arrived: kind is "user" or "kick". Returns what the
        model does next."""
        raise NotImplementedError

    def result(self, text: str) -> Action:
        """The harness answered the model's last call. Returns what the model
        does next."""
        raise NotImplementedError
