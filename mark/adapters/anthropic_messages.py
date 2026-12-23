"""Adapter for Claude models, through Anthropic's Messages API.

This is the one adapter that needs a package from outside the standard
library: the official `anthropic` SDK. It is installed in the project's own
environment, `.venv`, so a Claude run is started with `.venv/bin/python`.

How a conversation is sent:

- The prompt that describes Mark is the `system` field, and the eleven tools
  go in `tools`. Both stay byte-for-byte the same for every request. A cache
  mark on the prompt lets every test read them back cheaply, and a second,
  automatic mark follows the end of each conversation as it grows.
- The model is asked for one call at a time, to match Mark's loop.
- Claude thinks before it answers and that cannot be switched off. A summary
  of the thinking is asked for, and it is stored as Mark's thinking.
- Every reply is sent back exactly as it came, thinking included, and nothing
  earlier in the conversation is ever edited. The API ties a model's thinking
  to the conversation it was produced in and rejects one that was changed.
- Refusal fallbacks are left off on purpose. With them, a request the model
  declined would be answered by a different model, and the score would no
  longer be this model's. A declined request ends the test and is reported.
"""

from __future__ import annotations

import threading
from pathlib import Path

import anthropic

from .base import Action, Adapter, AdapterError, Usage
from .openai_chat import chat_tools, safe_call
from .openai_responses import NOT_RUN, PROMPT_FILE, read_key

MAX_TOKENS = 16000      # thinking counts toward this, so it is sized for both
MAX_RETRIES = 8         # the SDK waits and retries on rate limits and overload

_clients: dict[str, anthropic.Anthropic] = {}
_clients_lock = threading.Lock()


def client_for(key_file: Path) -> anthropic.Anthropic:
    """One client for the whole run. It is safe to share between threads."""
    with _clients_lock:
        name = str(key_file)
        if name not in _clients:
            _clients[name] = anthropic.Anthropic(api_key=read_key(key_file), max_retries=MAX_RETRIES)
        return _clients[name]


def claude_tools() -> list[dict]:
    """The tool list in the Messages API's shape. Optional line numbers may
    be left out, as for the local models."""
    return [{"name": t["function"]["name"], "description": t["function"]["description"],
             "input_schema": t["function"]["parameters"]} for t in chat_tools()]


class AnthropicAdapter(Adapter):
    def __init__(self, model: str, key_file: Path, effort: str = "medium"):
        super().__init__()
        self.model = model
        self.name = f"anthropic:{model}"
        self.effort = effort
        self.client = client_for(key_file)
        self._prompt = PROMPT_FILE.read_text()
        self._tools = claude_tools()
        self.messages: list[dict] = []
        self._call_id: str | None = None
        self._extra_ids: list[str] = []

    # ---- the conversation ------------------------------------------------

    def start(self, opening: str, test: dict) -> None:
        self.messages = [{"role": "user", "content": "[harness]\n" + opening}]

    def message(self, kind: str, text: str, step_index: int) -> Action:
        label = "[harness]" if kind == "kick" else "[user]"
        content = self._unanswered() + [{"type": "text", "text": f"{label}\n{text}"}]
        self.messages.append({"role": "user", "content": content})
        return self._ask()

    def result(self, text: str) -> Action:
        answered = [{"type": "tool_result", "tool_use_id": self._call_id, "content": text}]
        self._call_id = None
        self.messages.append({"role": "user", "content": answered + self._unanswered()})
        return self._ask()

    def _unanswered(self) -> list[dict]:
        """Every tool call has to get an answer, or the API rejects the next
        request. Calls that were never run get a fixed answer."""
        ids = ([self._call_id] if self._call_id else []) + self._extra_ids
        self._call_id, self._extra_ids = None, []
        return [{"type": "tool_result", "tool_use_id": i, "content": NOT_RUN, "is_error": True} for i in ids]

    # ---- one request -------------------------------------------------------

    def _ask(self) -> Action:
        response = self._create()
        usage = response.usage
        read = usage.cache_read_input_tokens or 0
        written = usage.cache_creation_input_tokens or 0
        self.usage.add(Usage(requests=1, input_tokens=usage.input_tokens + read + written, cached_tokens=read,
                             cache_write_tokens=written, output_tokens=usage.output_tokens))

        if response.stop_reason == "refusal":
            category = getattr(response.stop_details, "category", None) or "no category given"
            raise AdapterError(f"the model declined this request ({category})")

        # The reply goes back into the conversation exactly as it came.
        self.messages.append({"role": "assistant", "content": response.content})

        thinking: list[str] = []
        said: list[str] = []
        calls = []
        for block in response.content:
            if block.type == "thinking":
                if block.thinking.strip():
                    thinking.append(block.thinking.strip())
            elif block.type == "text":
                if block.text.strip():
                    said.append(block.text.strip())
            elif block.type == "tool_use":
                calls.append(block)

        if calls:
            first = calls[0]
            self._call_id = first.id
            self._extra_ids = [c.id for c in calls[1:]]
            args = first.input if isinstance(first.input, dict) else {}
            line, text = safe_call(first.name, args)
            # Anything the model said alongside a call counts as thinking.
            return Action("call", thinking="\n".join(thinking + said), call=line, body=text)
        return Action("echo", thinking="\n".join(thinking), text="\n\n".join(said))

    def _create(self):
        try:
            return self.client.messages.create(
                model=self.model,
                max_tokens=MAX_TOKENS,
                system=[{"type": "text", "text": self._prompt, "cache_control": {"type": "ephemeral"}}],
                tools=self._tools,
                tool_choice={"type": "auto", "disable_parallel_tool_use": True},
                thinking={"type": "adaptive", "display": "summarized"},
                output_config={"effort": self.effort},
                cache_control={"type": "ephemeral"},
                messages=self.messages,
            )
        except anthropic.BadRequestError as e:
            message = str(e.message)
            if "too long" in message.lower() or "context" in message.lower():
                raise AdapterError("the conversation outgrew the model's context window") from None
            raise AdapterError(f"the API rejected the request: {message[:300]}") from None
        except (anthropic.AuthenticationError, anthropic.PermissionDeniedError):
            raise AdapterError("the API key was not accepted") from None
        except anthropic.NotFoundError:
            raise AdapterError(f"the API does not know the model {self.model}") from None
        except anthropic.RateLimitError:
            raise AdapterError(f"still rate limited after {MAX_RETRIES} retries") from None
        except anthropic.APIStatusError as e:
            raise AdapterError(f"HTTP {e.status_code}: {str(e.message)[:300]}") from None
        except anthropic.APIConnectionError:
            raise AdapterError("could not reach the Anthropic API") from None
