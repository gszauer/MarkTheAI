"""Adapter for a model that was trained on Mark's own format.

Such a model needs no translation. The conversation opens with the file list. Checkpoints trained
with the earlier tool description receive that turn first. Everything so far is sent as plain text in Mark's
format, ending on <|assistant|>, and the model writes one
turn: its thinking, then a call or a reply. It stops at the tag that would start the next turn.

The model sits behind an OpenAI-style address that completes text, such as a Hugging Face
endpoint running vLLM. Uses only the standard library.
"""

from __future__ import annotations

import json
import time
import urllib.error
import urllib.request
from pathlib import Path
from typing import Callable

from ..harness.format import ASSISTANT, CALL, ECHO, HARNESS, TOOL_NOTE, USER, Turn, parse_assistant, render
from .base import Action, Adapter, AdapterError, Usage
from .openai_responses import read_key

MAX_TOKENS = 4096       # one turn; the longest is a call that writes a whole file
# Every assistant turn starts with a thought. When Mark opens one with a call or a reply instead, the turn is asked
# again with the four tags that would end the thought held back for its first THOUGHT_LEAD tokens, and then written on
# freely. A turn that opens with a thought is untouched. The app does the same (iOSApp/Sources/Models.swift).
THOUGHT_LEAD = 12
class NativeAdapter(Adapter):
    def __init__(self, model: str, base_url: str, key_file: Path | None = None, temperature: float = 0.0,
                 max_tokens: int | None = None, timeout: float = 600.0, max_tries: int = 6,
                 post: Callable[[dict], dict] | None = None, *, tool_note: bool | None = None,
                 seed: int | None = None, tag_ids: list[int] | None = None, thought_lead: bool = True):
        super().__init__()
        self.model = model
        self.tool_note = bool(tool_note)
        self.name = f"mark:{model}"
        self.base_url = base_url.rstrip("/")
        self.temperature = temperature
        self.seed = seed
        self.max_tokens = max_tokens or MAX_TOKENS
        self.timeout = timeout
        self.max_tries = max_tries
        self._key = read_key(key_file) if key_file else None
        self._post = post or self._send                      # a test passes its own, so no server is needed
        self.thought_lead = thought_lead                     # off only for tests that replay text written without thoughts
        self._tag_ids = tag_ids                              # the ids of <|call|>, <|echo|>, <|user|> and <|harness|>, read from the server when first needed
        self.turns: list[Turn] = []

    # ---- the conversation ------------------------------------------------

    def start(self, opening: str, test: dict) -> None:
        self.turns = [Turn("harness", opening)]
        if self.tool_note:
            self.turns.insert(0, Turn("harness", TOOL_NOTE))

    def message(self, kind: str, text: str, step_index: int) -> Action:
        self.turns.append(Turn("harness" if kind == "kick" else "user", text))
        return self._ask()

    def result(self, text: str) -> Action:
        self.turns.append(Turn("harness", text))
        return self._ask()

    # ---- one request -------------------------------------------------------

    def prompt(self) -> str:
        """Everything so far, exactly as a training conversation has it, with Mark's turn opened."""
        return render(self.turns, close=False) + "\n" + ASSISTANT

    def _ask(self) -> Action:
        body = {"model": self.model, "prompt": self.prompt(), "max_tokens": self.max_tokens,
                "temperature": self.temperature, "stop": [HARNESS, USER]}
        if self.seed is not None:
            body["seed"] = (self.seed + self.usage.requests) % (2**31 - 1)
        text = self._complete(body)
        turn = parse_assistant(text)
        if self.thought_lead and not turn.thinking.strip() and text.lstrip("\n").startswith((CALL, ECHO)):
            # The turn skipped its thought: ask again with the tags held back for its first few tokens.
            bias = {str(i): -100 for i in self.tag_ids()}
            head = self._complete({**body, "max_tokens": THOUGHT_LEAD, "logit_bias": bias})
            text = head + self._complete({**body, "prompt": body["prompt"] + head})
            turn = parse_assistant(text)
        self.turns.append(turn)
        if turn.is_call:
            return Action("call", thinking=turn.thinking, call=turn.call, body=turn.body)
        return Action("echo", thinking=turn.thinking, text=turn.text)

    def _complete(self, body: dict) -> str:
        data = self._post(body)
        usage = data.get("usage") or {}
        self.usage.add(Usage(requests=1, input_tokens=usage.get("prompt_tokens", 0), output_tokens=usage.get("completion_tokens", 0)))
        return (data.get("choices") or [{}])[0].get("text") or ""

    def tag_ids(self) -> list[int]:
        """The token ids of the tags that end a thought, from the server's tokenizer (vLLM's /tokenize)."""
        if self._tag_ids is None:
            ids = []
            for tag in (CALL, ECHO, USER, HARNESS):
                root = self.base_url.removesuffix("/v1")
                request = urllib.request.Request(root + "/tokenize", method="POST", headers={"Content-Type": "application/json", **(
                    {"Authorization": "Bearer " + self._key} if self._key else {})},
                    data=json.dumps({"model": self.model, "prompt": tag, "add_special_tokens": False}).encode("utf-8"))
                with urllib.request.urlopen(request, timeout=self.timeout) as response:
                    tokens = json.load(response)["tokens"]
                if len(tokens) != 1:
                    raise AdapterError(f"{tag} is not one token for this model: {tokens}")
                ids += tokens
            self._tag_ids = ids
        return self._tag_ids

    def _send(self, body: dict) -> dict:
        headers = {"Content-Type": "application/json"}
        if self._key:
            headers["Authorization"] = "Bearer " + self._key
        delay, last = 2.0, "no response"
        for _ in range(self.max_tries):
            request = urllib.request.Request(self.base_url + "/completions", data=json.dumps(body).encode("utf-8"),
                                             method="POST", headers=headers)
            try:
                with urllib.request.urlopen(request, timeout=self.timeout) as response:
                    return json.load(response)
            except urllib.error.HTTPError as e:
                detail = e.read().decode("utf-8", "replace")[:300]
                last = f"HTTP {e.code}: {detail}"
                if e.code == 400 and ("context" in detail.lower() or "maximum" in detail.lower()):
                    raise AdapterError("the conversation outgrew the model's context window") from None
                if e.code not in (429, 500, 502, 503, 504):
                    raise AdapterError(last) from None
            except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
                last = f"network error: {getattr(e, 'reason', e)}"
            time.sleep(min(delay, 60.0))
            delay *= 2
        raise AdapterError(f"gave up after {self.max_tries} tries ({last})")
