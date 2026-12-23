"""Adapter for open models served through an OpenAI-style chat endpoint:
on this machine (LM Studio, Bionic, llama.cpp, Ollama) or on a rented GPU
(a Hugging Face Inference Endpoint running vLLM).

A local model has a tool-calling format it was trained on, and a server may
or may not render it. So this adapter can work two ways:

  native   The tools go in the request's `tools` field. The server puts them
           into the model's own format and parses the calls back out. Use it
           when the server does that for the model (Qwen3 does).

  llama    The server ignores `tools` for this model, so the adapter builds
           the whole prompt itself, exactly as Llama 3.2's own chat template
           does, and sends it to the plain completions endpoint. The tool
           list goes in the first user message, the model answers with JSON,
           {"name": ..., "parameters": {...}}, and results come back under
           the "ipython" role the model was trained on.

  llama-chat  The same tool list and JSON answers as `llama`, but sent through
           the chat endpoint, so the server builds the prompt. Results then
           come back under a "tool" role. Kept to measure how much the exact
           prompt format matters.

  gemma4   Gemma 4 has its own tool format, and the server has no reader for
           it. The tools still go in the request, so the model's template
           writes them into the prompt, but the server is told not to look
           for calls. The reply comes back raw and the adapter reads Gemma's
           call, `<|tool_call>call:name{key:<|"|>text<|"|>}<tool_call|>`, and
           its thinking, `<|channel>thought ... <channel|>`, itself.

  granite  The same way of working, for IBM's Granite 4.0 and 4.1, which
           write a call as JSON between <tool_call> and </tool_call>.

  granite42  The same again for Granite 4.2, which writes a call as
           <function=name><parameter=key>value</parameter></function> and
           thinks between <think> and </think>.

Either way the model's thinking, call and reply end up as Mark's thinking,
call line and echo, so the run is stored and judged like any other.
"""

from __future__ import annotations

import copy
import json
import re
import time
import urllib.error
import urllib.request
from pathlib import Path

from .base import Action, Adapter, AdapterError, Usage
from .openai_responses import PROMPT_FILE, TOOLS, read_key, to_call

WAIT_FOR_SERVER = 600      # seconds to keep trying while a hosted endpoint starts up or is busy


class OutOfRoom(AdapterError):
    """The request did not fit the model's context window. `detail` is what
    the server said, which on vLLM gives the sizes."""

    def __init__(self, detail: str):
        super().__init__("the conversation outgrew the model's context window")
        self.detail = detail

THINK = re.compile(r"<think>(.*?)</think>", re.DOTALL)
OPEN_THINK = re.compile(r"<think>(.*)$", re.DOTALL)

# The words Llama 3.2's chat template puts in front of the tool list.
LLAMA_PREAMBLE = (
    "Given the following functions, please respond with a JSON for a function call "
    "with its proper arguments that best answers the given prompt.\n\n"
    'Respond in the format {"name": function name, "parameters": dictionary of argument name and its value}.'
    "Do not use variables.\n\n"
)


def chat_tools() -> list[dict]:
    """The tool list in the chat API's shape. A number that may be null
    becomes a plain integer that may be left out: a local server holds the
    model to the declared type, so "null" could never be sent. The wording
    is changed to match, so the model is not told to send a null it cannot."""
    out = []
    for tool in TOOLS:
        params = copy.deepcopy(tool["parameters"])
        params.pop("additionalProperties", None)
        description = tool["description"]
        for name, prop in list(params["properties"].items()):
            if isinstance(prop.get("type"), list):
                prop["type"] = next(t for t in prop["type"] if t != "null")
                prop["description"] = prop["description"].replace(", or null.", ". Optional.")
                params["required"] = [r for r in params["required"] if r != name]
                description = description.replace("leave both null", "leave both out")
        out.append({"type": "function", "function": {
            "name": tool["name"], "description": description, "parameters": params}})
    return out


TOOL_NAMES = {t["name"] for t in TOOLS}

LLAMA_STOP = ["<|eot_id|>", "<|eom_id|>"]

# Gemma 4 marks a string with <|"|> on both sides, a call with <|tool_call>
# and <tool_call|>, and thinking with <|channel>thought and <channel|>. After
# a call it expects the answer under <|tool_response>, so writing stops there.
GEMMA_QUOTE = '<|"|>'
GEMMA_STOP = ["<|tool_response>"]
GEMMA_THOUGHT = re.compile(r"<\|channel>thought\n?(.*?)(?:<channel\|>|$)", re.DOTALL)
GEMMA_CALL = re.compile(r"<\|tool_call>call:([\w\-]+)\{(.*?)\}(?:<tool_call\|>|\s*$)", re.DOTALL)
GEMMA_MARKS = re.compile(r"<\|?/?[a-z_]+\|?>")


def gemma_arguments(text: str) -> dict:
    """The arguments of a Gemma 4 call: `key:value` pairs with commas between,
    where a string sits between two <|"|> marks and may hold anything."""
    args: dict = {}
    at = 0
    while at < len(text):
        key = re.match(r"[\s,]*([\w\-]+)\s*:", text[at:])
        if not key:
            break
        at += key.end()
        if text.startswith(GEMMA_QUOTE, at):
            end = text.find(GEMMA_QUOTE, at + len(GEMMA_QUOTE))
            end = len(text) if end < 0 else end
            value: object = text[at + len(GEMMA_QUOTE):end]
            at = end + len(GEMMA_QUOTE)
        else:
            bare = re.match(r"[^,}]*", text[at:])
            raw = bare[0].strip()
            at += bare.end()
            if re.fullmatch(r"-?\d+", raw):
                value = int(raw)
            elif re.fullmatch(r"-?\d+\.\d+", raw):
                value = float(raw)
            else:
                value = {"true": True, "false": False, "null": None}.get(raw, raw)
        args[key[1]] = value
    return args


GRANITE_MARKS = re.compile(r"<\|[a-z_]+\|>|</?tool_call>|</?tool_response>")
GRANITE_FUNCTION = re.compile(r"<function=([\w\-]+)>(.*?)(?:</function>|$)", re.DOTALL)
GRANITE_PARAMETER = re.compile(r"<parameter=([\w\-]+)>\n?(.*?)\n?</parameter>", re.DOTALL)


def read_granite(content: str) -> tuple[str, str, tuple[str, dict] | None]:
    """A raw Granite 4.0 or 4.1 reply: what it said, and its first call, which
    is JSON with a name and arguments after a <tool_call> mark."""
    at = content.find("<tool_call>")
    found = find_json_call(content[at:]) if at >= 0 else None
    if not found:
        return "", GRANITE_MARKS.sub("", content).strip(), None
    obj, _ = found
    args = obj.get("arguments") or obj.get("parameters") or {}
    return "", GRANITE_MARKS.sub("", content[:at]).strip(), (obj["name"], args if isinstance(args, dict) else {})


def read_granite42(content: str) -> tuple[str, str, tuple[str, dict] | None]:
    """A raw Granite 4.2 reply: its thinking, what it said, and its first
    call. Every value arrives as text, so whole numbers are turned back
    into numbers."""
    thinking, rest = split_thinking(content)
    if "</think>" in rest and "<think>" not in rest:      # thinking that began before the reply did
        head, _, rest = rest.partition("</think>")
        thinking = "\n".join(x for x in (thinking, head.strip()) if x)
    at = rest.find("<tool_call>")
    found = GRANITE_FUNCTION.search(rest[at:]) if at >= 0 else GRANITE_FUNCTION.search(rest)
    if not found or found[1] not in TOOL_NAMES:
        return thinking, GRANITE_MARKS.sub("", rest).strip(), None
    args = {k: (int(v) if re.fullmatch(r"-?\d+", v.strip()) and k != "text" else v) for k, v in GRANITE_PARAMETER.findall(found[2])}
    before = rest[:at] if at >= 0 else rest[:found.start()]
    return thinking, GRANITE_MARKS.sub("", before).strip(), (found[1], args)


def read_gemma(content: str) -> tuple[str, str, tuple[str, dict] | None]:
    """A raw Gemma 4 reply as thinking, what it said, and its first call."""
    # After a tool result the model carries on thinking in the same turn, and
    # the reply then starts inside a thought with no opening mark.
    head, closed, tail = content.partition("<channel|>")
    if closed and "<|channel>" not in head:
        content = "<|channel>thought\n" + head + closed + tail
    thinking = "\n".join(t.strip() for t in GEMMA_THOUGHT.findall(content) if t.strip())
    rest = GEMMA_THOUGHT.sub("", content)
    found = GEMMA_CALL.search(rest)
    call = (found[1], gemma_arguments(found[2])) if found else None
    if found:
        rest = rest[:found.start()]
    return thinking, GEMMA_MARKS.sub("", rest).strip(), call


def render_llama(messages: list[dict]) -> str:
    """The conversation in Llama 3's prompt format, ending where the model
    is to speak. The server adds the start-of-text token itself."""
    parts = [f"<|start_header_id|>{m['role']}<|end_header_id|>\n\n{m['content'].strip()}<|eot_id|>"
             for m in messages]
    return "".join(parts) + "<|start_header_id|>assistant<|end_header_id|>\n\n"


def safe_call(name: str, args: dict) -> tuple[str, str | None]:
    """A call line for whatever the model sent. Arguments of the wrong kind
    still become a line, so the harness can answer with its usual error.

    A read with both line numbers at 0 is a read with no range. A model held
    to integers has no other way to say "not given", and no file has a line 0.
    """
    if name == "read" and args.get("start") in (0, "0", None, "") and args.get("end") in (0, "0", None, ""):
        args = {k: v for k, v in args.items() if k not in ("start", "end")}
    try:
        return to_call(name, args)
    except Exception:   # noqa: BLE001 - nothing a model sends should end the test
        return str(name), None


def find_json_call(text: str) -> tuple[dict, int] | None:
    """The first JSON object in the text that names one of the tools.
    Returns the object and where it starts."""
    decoder = json.JSONDecoder()
    for match in re.finditer(r"\{", text):
        try:
            obj, _ = decoder.raw_decode(text[match.start():])
        except json.JSONDecodeError:
            continue
        if isinstance(obj, dict) and obj.get("name") in TOOL_NAMES:
            return obj, match.start()
    return None


def split_thinking(content: str, reasoning: str = "") -> tuple[str, str]:
    """Separate a model's thinking from what it said. Thinking can arrive in
    its own field or inside <think> tags."""
    thoughts = [reasoning.strip()] if reasoning and reasoning.strip() else []
    thoughts += [m.strip() for m in THINK.findall(content) if m.strip()]
    said = THINK.sub("", content)
    cut_off = OPEN_THINK.search(said)        # thinking that never closed
    if cut_off:
        thoughts.append(cut_off.group(1).strip())
        said = said[:cut_off.start()]
    return "\n".join(thoughts), said.strip()


# The formats the adapter reads itself: the reader, and what the request adds.
RAW_FORMATS = {
    "gemma4": (read_gemma, {"stop": GEMMA_STOP, "chat_template_kwargs": {"enable_thinking": True}}),
    "granite": (read_granite, {}),
    "granite42": (read_granite42, {"chat_template_kwargs": {"enable_thinking": True}}),
}


class ChatAdapter(Adapter):
    def __init__(self, model: str, base_url: str = "http://localhost:1234/v1", tool_format: str = "native",
                 temperature: float | None = None, max_tokens: int = 1500,
                 key_file: Path | None = None, timeout: float = 600.0, name: str | None = None,
                 kind: str = "local", repetition_penalty: float | None = None):
        super().__init__()
        if tool_format not in ("native", "llama", "llama-chat", *RAW_FORMATS):
            raise ValueError(tool_format)
        self.model = model                       # the identifier the server knows this copy by
        self.name = f"{kind}:{name or model}"    # the name the results are stored under
        # A hosted endpoint wants a token. It is read here and never printed.
        self._key = read_key(key_file) if key_file else None
        self.base = base_url.rstrip("/")
        self.tool_format = tool_format
        self.temperature = temperature
        self.max_tokens = max_tokens
        # vLLM applies no repetition penalty unless asked. LM Studio and Bionic
        # apply 1.1 by default, so a hosted run sets it to match a local one.
        self.repetition_penalty = repetition_penalty
        self.timeout = timeout
        self._prompt = PROMPT_FILE.read_text()
        self._tools = chat_tools()
        self.messages: list[dict] = []
        self._opening = ""
        self._first = True
        self._call_id: str | None = None

    # ---- the conversation ------------------------------------------------

    def start(self, opening: str, test: dict) -> None:
        system = self._prompt
        if self.tool_format in ("llama", "llama-chat"):
            system = "Environment: ipython\n\n" + system
        self.messages = [{"role": "system", "content": system}]
        self._opening = "[harness]\n" + opening + "\n\n"
        self._first = True

    def message(self, kind: str, text: str, step_index: int) -> Action:
        label = "[harness]" if kind == "kick" else "[user]"
        content = f"{label}\n{text}"
        if self._first:
            content = self._opening + content
            if self.tool_format in ("llama", "llama-chat"):
                listing = "".join(json.dumps(t, indent=4) + "\n\n" for t in self._tools)
                content = LLAMA_PREAMBLE + listing + content
            self._first = False
        self.messages.append({"role": "user", "content": content})
        return self._ask()

    def result(self, text: str) -> Action:
        if self.tool_format == "native" or self.tool_format in RAW_FORMATS:
            self.messages.append({"role": "tool", "tool_call_id": self._call_id or "call", "content": text})
        elif self.tool_format == "llama":
            self.messages.append({"role": "ipython", "content": text})
        else:
            self.messages.append({"role": "tool", "content": text})
        return self._ask()

    # ---- one request -------------------------------------------------------

    def _ask(self) -> Action:
        body = {"model": self.model, "max_tokens": self.max_tokens}
        if self.temperature is not None:
            body["temperature"] = self.temperature
        if self.repetition_penalty is not None:
            body["repetition_penalty"] = self.repetition_penalty
        if self.tool_format == "native":
            body["messages"] = self.messages
            body["tools"] = self._tools
            path = "/chat/completions"
        elif self.tool_format == "llama-chat":
            body["messages"] = self.messages
            path = "/chat/completions"
        elif self.tool_format in RAW_FORMATS:
            # The tools go in, so the model's own template writes them into
            # the prompt; the server is told not to look for calls, and the
            # reply comes back with its marks left in for the adapter to read.
            body.update(messages=self.messages, tools=self._tools, tool_choice="none", skip_special_tokens=False)
            body.update(RAW_FORMATS[self.tool_format][1])
            path = "/chat/completions"
        else:
            body["prompt"] = render_llama(self.messages)
            body["stop"] = LLAMA_STOP
            path = "/completions"
        try:
            data = self._post(path, body)
        except OutOfRoom as e:
            # vLLM refuses a request whose prompt plus the longest allowed
            # reply would not fit, even when a shorter reply would. Ask again
            # for whatever room is left, as a local server would have given.
            sizes = re.search(r"maximum context length is (\d+) tokens.*?(\d+) in the (?:messages|prompt)", e.detail, re.DOTALL)
            room = int(sizes[1]) - int(sizes[2]) - 16 if sizes else 0
            if room < 64 or room >= body["max_tokens"]:
                raise
            body["max_tokens"] = room
            data = self._post(path, body)
        usage = data.get("usage") or {}
        self.usage.add(Usage(
            requests=1, input_tokens=usage.get("prompt_tokens", 0), output_tokens=usage.get("completion_tokens", 0),
            reasoning_tokens=(usage.get("completion_tokens_details") or {}).get("reasoning_tokens", 0)))
        choices = data.get("choices") or [{}]
        message = choices[0].get("message") or {}
        if self.tool_format == "llama":
            message = {"content": (choices[0].get("text") or "").replace("<|python_tag|>", "")}
        content = message.get("content") or ""
        thinking, said = split_thinking(content, message.get("reasoning_content") or message.get("reasoning") or "")

        if self.tool_format in RAW_FORMATS:
            thinking, said, call = RAW_FORMATS[self.tool_format][0](content)
            if not thinking:
                thinking = (message.get("reasoning") or message.get("reasoning_content") or "").strip()
            if call:
                name, args = call
                self._call_count = getattr(self, "_call_count", 0) + 1
                self._call_id = f"call_{self._call_count}"
                self.messages.append({"role": "assistant", "content": said, "tool_calls": [{
                    "id": self._call_id, "type": "function",
                    "function": {"name": name, "arguments": json.dumps(args)}}]})
                line, text = safe_call(name, args)
                return Action("call", thinking="\n".join(x for x in (thinking, said) if x), call=line, body=text)
            self.messages.append({"role": "assistant", "content": said})
            return Action("echo", thinking=thinking, text=said)

        if self.tool_format == "native":
            calls = message.get("tool_calls") or []
            if calls:
                first = calls[0]
                fn = first.get("function") or {}
                self._call_id = first.get("id") or "call"
                try:
                    args = json.loads(fn.get("arguments") or "{}")
                    if not isinstance(args, dict):
                        args = {}
                except json.JSONDecodeError:
                    args = {}
                # Only the first call runs, so only the first goes into the history.
                self.messages.append({"role": "assistant", "content": said, "tool_calls": [first]})
                line, text = safe_call(fn.get("name", ""), args)
                return Action("call", thinking="\n".join(x for x in (thinking, said) if x), call=line, body=text)
            self.messages.append({"role": "assistant", "content": said})
            return Action("echo", thinking=thinking, text=said)

        # llama: the call is JSON in the reply itself
        self.messages.append({"role": "assistant", "content": content})
        found = find_json_call(said)
        if found:
            obj, at = found
            args = obj.get("parameters") or obj.get("arguments") or {}
            if not isinstance(args, dict):
                args = {}
            line, text = safe_call(obj["name"], args)
            before = said[:at].strip()
            return Action("call", thinking="\n".join(x for x in (thinking, before) if x), call=line, body=text)
        return Action("echo", thinking=thinking, text=said)

    def _post(self, path: str, body: dict) -> dict:
        headers = {"Content-Type": "application/json"}
        if self._key:
            headers["Authorization"] = "Bearer " + self._key
        payload = json.dumps(body).encode("utf-8")
        started, delay = time.time(), 2.0
        while True:
            request = urllib.request.Request(self.base + path, data=payload, method="POST", headers=headers)
            try:
                with urllib.request.urlopen(request, timeout=self.timeout) as response:
                    data = json.load(response)
                break
            except urllib.error.HTTPError as e:
                detail = e.read().decode("utf-8", "replace")[:300]
                low = detail.lower()
                if ("exceed" in low and "context" in low) or "maximum context length" in low:
                    raise OutOfRoom(detail) from None
                if e.code in (401, 403):
                    raise AdapterError("the server did not accept the token") from None
                # A hosted endpoint answers 502, 503 or 429 while it starts up or is busy.
                if e.code in (429, 502, 503) and time.time() - started < WAIT_FOR_SERVER:
                    time.sleep(delay)
                    delay = min(delay * 1.5, 30.0)
                    continue
                raise AdapterError(f"HTTP {e.code}: {detail}") from None
            except (urllib.error.URLError, TimeoutError, ConnectionError) as e:
                raise AdapterError(f"could not reach the server: {getattr(e, 'reason', e)}") from None
        if "error" in data and not data.get("choices"):
            raise AdapterError(str(data["error"])[:300])
        return data
