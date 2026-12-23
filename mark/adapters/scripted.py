"""Adapters that follow a script instead of asking a model.

They exist to test the tests:

- "solution" plays the correct calls that come with each test. If the checks
  fail on the right outcome, the checks are wrong.
- "nothing" never calls a tool and gives an empty answer. If the checks pass
  anyway, they prove nothing.
"""

from __future__ import annotations

from .base import Action, Adapter


class ScriptedAdapter(Adapter):
    def __init__(self, mode: str = "solution"):
        super().__init__()
        if mode not in ("solution", "nothing"):
            raise ValueError(mode)
        self.mode = mode
        self.name = mode
        self.test: dict = {}
        self.queue: list[dict] = []
        self.seen_steps: set[int] = set()

    def start(self, opening: str, test: dict) -> None:
        self.test = test

    def _next(self) -> Action:
        if self.mode == "nothing" or not self.queue:
            return Action("echo", text="OK." if self.mode == "nothing" else "")
        item = self.queue.pop(0)
        if "call" in item:
            return Action("call", thinking=item.get("thinking", ""), call=item["call"], body=item.get("body"))
        return Action("echo", thinking=item.get("thinking", ""), text=item.get("echo", ""))

    def message(self, kind: str, text: str, step_index: int) -> Action:
        step = self.test["steps"][step_index]
        # The second message inside one step is the answer to a question the
        # script asked, so the script continues with its second part.
        key = "solution_after" if step_index in self.seen_steps else "solution"
        self.seen_steps.add(step_index)
        self.queue = [dict(item) for item in step.get(key, [])]
        return self._next()

    def result(self, text: str) -> Action:
        return self._next()
