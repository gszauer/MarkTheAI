"""Adapter for OpenAI models, through the Responses API.

The model is told about Mark's tools with a prompt and the API's own tool
definitions. Its tool calls are turned into Mark's call lines, and its
reasoning summary and reply into Mark's thinking and echo, so that the run
is stored and judged in Mark's format like any other.

Uses only the standard library. The API key is read from a file at run time
and is never printed or written anywhere.
"""

from __future__ import annotations

import os
import json
import re
import time
import urllib.error
import urllib.request
from pathlib import Path

from .base import Action, Adapter, AdapterError, Usage

URL = "https://api.openai.com/v1/responses"
# The rules a model is given when it is scored as Mark. The first edition's file is the one every recorded
# score of the original 300 tests used, so it stays as it is. The second edition's tests (who Mark is, what is
# outside its job, files handled directly) are only fair with the rules that describe them: set MARK_EDITION=2.
PROMPT_FILE = Path(__file__).with_name("system_prompt_2.md" if os.environ.get("MARK_EDITION") == "2" else "system_prompt.md")
NOT_RUN = "Only one call runs at a time. This call was not run."
NO_RETRY_CODES = {
    "credit_balance_exhausted", "organization_spend_limit_exceeded",
    "project_spend_limit_exceeded", "organization_usage_limit_exceeded",
    "insufficient_quota",
}


def _tool(name: str, description: str, properties: dict) -> dict:
    return {
        "type": "function", "name": name, "description": description, "strict": True,
        "parameters": {"type": "object", "properties": properties,
                       "required": list(properties), "additionalProperties": False},
    }


_FILE = {"type": "string", "description": "The file name, such as food-log.md."}
_TEXT = {"type": "string", "description": "The lines to write, as markdown. Separate lines with newlines."}

TOOLS = [
    _tool("read", "Show a file with every line numbered. Shows at most 200 lines and says how long the "
                  "file is. Give start and end to read part of a long file; leave both null to read from the top.",
          {"file": _FILE,
           "start": {"type": ["integer", "null"], "description": "First line to read, or null."},
           "end": {"type": ["integer", "null"], "description": "Last line to read, or null."}}),
    _tool("search", "Look for text in every file, ignoring case. Shows each match with five lines before "
                    "and after it, numbered, grouped by file. Shows at most 20 matches.",
          {"text": {"type": "string", "description": "The text to look for."}}),
    _tool("make", "Create a new file with the given content. Fails if the file already exists.",
          {"file": _FILE, "text": _TEXT}),
    _tool("write", "Replace the whole content of a file that exists.",
          {"file": _FILE, "text": _TEXT}),
    _tool("append", "Add lines at the end of a file.",
          {"file": _FILE, "text": _TEXT}),
    _tool("insert", "Add lines after a given line number. The line must have been shown to you by read, "
                    "search or one of your own edits. Line 0 means the top of the file.",
          {"file": _FILE,
           "after_line": {"type": "integer", "description": "The line number to insert after."},
           "text": _TEXT}),
    _tool("replace", "Replace a range of lines with new text. The lines must have been shown to you by "
                     "read, search or one of your own edits. For one line, start and end are the same. "
                     "Empty text deletes the lines.",
          {"file": _FILE,
           "start": {"type": "integer", "description": "First line to replace."},
           "end": {"type": "integer", "description": "Last line to replace."},
           "text": {"type": "string", "description": "The new lines, or an empty string to delete the lines."}}),
    _tool("rename", "Give a file a new name.",
          {"old": {"type": "string", "description": "The current file name."},
           "new": {"type": "string", "description": "The new file name."}}),
    _tool("delete", "Delete a file.", {"file": _FILE}),
    _tool("calc", "Do arithmetic with + - * / and parentheses. Returns the bare number.",
          {"expression": {"type": "string", "description": "Such as 320 + 450 + 610."}}),
    _tool("date", "Work out a date. The request starts from a date (2026-11-24), today or now. "
                  "Shift: 'today + 3 weeks', 'now - 2 hours'. Find a weekday: 'today next Fri', "
                  "'today last Tue'. Count days: 'today to 2027-03-03'.",
          {"request": {"type": "string", "description": "The date request."}}),
]


def _one_line(value) -> str:
    return " ".join(str(value).split())


def to_call(name: str, args: dict) -> tuple[str, str | None]:
    """Turn a tool call from the API into Mark's call line and body."""
    def text() -> str | None:
        value = args.get("text")
        if value is None:
            return None
        value = str(value)
        return value[:-1] if value.endswith("\n") else value

    file = _one_line(args.get("file", ""))
    if name == "read":
        start, end = args.get("start"), args.get("end")
        if start is None and end is None:
            return f"read {file}", None
        start = 1 if start is None else start
        end = start + 199 if end is None else end
        return f"read {file} {start}-{end}", None
    if name == "search":
        return f"search {_one_line(args.get('text', ''))}", None
    if name in ("make", "write", "append"):
        return f"{name} {file}", text()
    if name == "insert":
        return f"insert {file} {args.get('after_line', '')}", text()
    if name == "replace":
        return f"replace {file} {args.get('start', '')}-{args.get('end', '')}", text() or None
    if name == "rename":
        return f"rename {_one_line(args.get('old', ''))} {_one_line(args.get('new', ''))}", None
    if name == "delete":
        return f"delete {file}", None
    if name == "calc":
        return f"calc {_one_line(args.get('expression', ''))}", None
    if name == "date":
        return f"date {_one_line(args.get('request', ''))}", None
    return name, None


def read_key(path: Path) -> str:
    try:
        raw = Path(path).read_text()
    except OSError as e:
        raise AdapterError(f"could not read the key file at {path}: {e.strerror}") from None
    found = re.search(r"sk-[A-Za-z0-9_\-]+", raw)
    key = found.group(0) if found else raw.strip()
    if not key:
        raise AdapterError(f"the key file at {path} is empty")
    return key


class OpenAIAdapter(Adapter):
    _summary_ok = True   # set False for all adapters if the API refuses reasoning summaries

    def __init__(self, model: str, key_file: Path, effort: str = "medium",
                 timeout: float = 300.0, max_tries: int = 6):
        super().__init__()
        self.model = model
        self.name = f"openai:{model}"
        self.effort = effort
        self.timeout = timeout
        self.max_tries = max_tries
        self._key = read_key(key_file)
        self._prompt = PROMPT_FILE.read_text()
        self._prev_id: str | None = None
        self._first: list[dict] = []
        self._call_id: str | None = None
        self._extra_ids: list[str] = []

    # ---- the conversation ------------------------------------------------

    def start(self, opening: str, test: dict) -> None:
        self._first = [
            {"role": "developer", "content": self._prompt},
            {"role": "user", "content": "[harness]\n" + opening},
        ]

    def message(self, kind: str, text: str, step_index: int) -> Action:
        items = self._first + self._unanswered()
        self._first = []
        label = "[harness]" if kind == "kick" else "[user]"
        items.append({"role": "user", "content": f"{label}\n{text}"})
        return self._ask(items)

    def result(self, text: str) -> Action:
        items = [{"type": "function_call_output", "call_id": self._call_id, "output": text}]
        self._call_id = None
        return self._ask(items + self._unanswered())

    def _unanswered(self) -> list[dict]:
        """Every tool call has to get an answer, or the API rejects the next
        request. Calls that were never run get a fixed answer."""
        ids = self._extra_ids + ([self._call_id] if self._call_id else [])
        self._extra_ids, self._call_id = [], None
        return [{"type": "function_call_output", "call_id": i, "output": NOT_RUN} for i in ids]

    # ---- one request -------------------------------------------------------

    def _ask(self, items: list[dict]) -> Action:
        body = {
            "model": self.model, "input": items, "tools": TOOLS,
            "parallel_tool_calls": False,
            "reasoning": {"effort": self.effort},
        }
        if OpenAIAdapter._summary_ok:
            body["reasoning"]["summary"] = "auto"
        if self._prev_id:
            body["previous_response_id"] = self._prev_id
        data = self._post(body)
        self._prev_id = data.get("id")
        self._count(data.get("usage") or {})

        thinking: list[str] = []
        said: list[str] = []
        calls: list[dict] = []
        for item in data.get("output") or []:
            kind = item.get("type")
            if kind == "reasoning":
                for part in item.get("summary") or []:
                    if isinstance(part, dict) and part.get("text"):
                        thinking.append(part["text"].strip())
            elif kind == "message":
                for part in item.get("content") or []:
                    value = part.get("text") or part.get("refusal")
                    if value:
                        said.append(value.strip())
            elif kind == "function_call":
                calls.append(item)

        if calls:
            first = calls[0]
            self._call_id = first.get("call_id")
            self._extra_ids = [c.get("call_id") for c in calls[1:] if c.get("call_id")]
            try:
                args = json.loads(first.get("arguments") or "{}")
                if not isinstance(args, dict):
                    args = {}
            except json.JSONDecodeError:
                args = {}
            line, text = to_call(first.get("name", ""), args)
            # Anything the model said alongside a call counts as thinking.
            return Action("call", thinking="\n".join(thinking + said), call=line, body=text)
        return Action("echo", thinking="\n".join(thinking), text="\n\n".join(said))

    def _count(self, usage: dict) -> None:
        self.usage.add(Usage(
            requests=1,
            input_tokens=usage.get("input_tokens", 0),
            cached_tokens=(usage.get("input_tokens_details") or {}).get("cached_tokens", 0),
            output_tokens=usage.get("output_tokens", 0),
            reasoning_tokens=(usage.get("output_tokens_details") or {}).get("reasoning_tokens", 0),
        ))

    def _post(self, body: dict) -> dict:
        delay = 2.0
        last = "no response"
        for attempt in range(self.max_tries):
            request = urllib.request.Request(
                URL, data=json.dumps(body).encode("utf-8"), method="POST",
                headers={"Content-Type": "application/json", "Authorization": "Bearer " + self._key},
            )
            try:
                with urllib.request.urlopen(request, timeout=self.timeout) as response:
                    return json.load(response)
            except urllib.error.HTTPError as e:
                status = e.code
                try:
                    payload = json.loads(e.read().decode("utf-8", "replace"))
                    error = payload.get("error") or {}
                except (json.JSONDecodeError, AttributeError):
                    error = {}
                message = str(error.get("message") or e.reason)
                code = str(error.get("code") or "")
                last = f"HTTP {status}: {message}"
                if status == 400 and "summary" in message.lower() and "summary" in body.get("reasoning", {}):
                    # This account can't get reasoning summaries. Carry on without them.
                    OpenAIAdapter._summary_ok = False
                    body["reasoning"].pop("summary", None)
                    continue
                if status in (429, 500, 502, 503, 504) and code not in NO_RETRY_CODES:
                    wait = delay
                    retry_after = e.headers.get("Retry-After") if e.headers else None
                    if retry_after:
                        try:
                            wait = max(wait, float(retry_after))
                        except ValueError:
                            pass
                    time.sleep(min(wait, 60.0))
                    delay *= 2
                    continue
                raise AdapterError(last) from None
            except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
                last = f"network error: {getattr(e, 'reason', e)}"
                time.sleep(min(delay, 60.0))
                delay *= 2
        raise AdapterError(f"gave up after {self.max_tries} tries ({last})")
