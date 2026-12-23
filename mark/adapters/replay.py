"""An adapter that plays back a saved run instead of asking a model.

It feeds a test the calls and replies a model made the first time, so a run
can be scored again after the checks have changed, with no model and no cost.
It is only valid where the conversation would go the same way: the same
starting files and the same messages. Where the test now sends a message the
saved run never saw, there is nothing to play back and the test is marked
with an error, which means it needs a real run.
"""

from __future__ import annotations

import json
from pathlib import Path

from .base import Action, Adapter, AdapterError


class ReplayAdapter(Adapter):
    _cache: dict[str, dict] = {}

    def __init__(self, report: str | Path):
        super().__init__()
        key = str(report)
        if key not in self._cache:
            saved = json.loads((Path(report) / "results.json").read_text())
            self._cache[key] = {r["id"]: r for r in saved}
        self.saved_runs = self._cache[key]
        self.name = "replay"
        self.steps: list[dict] = []
        self.queue: list[Action] = []
        self.seen: set[int] = set()

    def start(self, opening: str, test: dict) -> None:
        saved = self.saved_runs.get(test["id"])
        if saved is None:
            raise AdapterError("the saved run does not have this test")
        self.name = saved.get("model", "replay")
        self.steps = saved["steps"]

    def message(self, kind: str, text: str, step_index: int) -> Action:
        if step_index >= len(self.steps):
            raise AdapterError("the saved run has no such step")
        if step_index in self.seen:
            if not self.queue:
                raise AdapterError("the test now answers a question, and the saved run stops there")
            return self.queue.pop(0)
        self.seen.add(step_index)
        step = self.steps[step_index]
        self.queue = [Action("call", call=c["call"], body=c.get("body")) for c in step["calls"]]
        self.queue.append(Action("echo", text=step["reply"]))
        if step.get("asked"):
            # The model asked and was answered. The question itself was not
            # saved, only that it came, so a stand-in is played first.
            return Action("echo", text="?")
        return self.queue.pop(0)

    def result(self, text: str) -> Action:
        if not self.queue:
            raise AdapterError("the saved run has no more turns for this step")
        return self.queue.pop(0)
