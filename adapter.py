"""Translate Brulion's English notebook environment to a native Mark session."""

import hashlib
import json
import re
import unicodedata
from collections import defaultdict
from datetime import datetime
from pathlib import Path

from mark.adapters.base import AdapterError
from mark.harness.format import plain
from mark.harness.session import SUPPLIED_REPLY_THOUGHT, Session
from mark.harness.store import valid_name

HERE = Path(__file__).resolve().parent
ROUNDS = 16  # Brulion assistantbench's MAX_ROUNDS
# Mark gets what the app gives it: the file list, the chat and the tool results. Never add an explanation of the notebook here.


def filename(path):
    stem = unicodedata.normalize("NFKD", path.removesuffix(".md").lower().replace("ł", "l"))
    name = re.sub(r"[^a-z0-9]+", "-", "".join(c for c in stem if not unicodedata.combining(c))).strip("-") + ".md"
    if not valid_name(name):
        raise ValueError(f"Cannot represent notebook path {path!r}")
    return name


def paths_for(paths):
    aliases = {}
    for path in paths:
        name = filename(path)
        if aliases.setdefault(name, path) != path:
            raise ValueError(f"Conflicting notebook paths for {name}")
    return aliases


def load(folder=HERE):
    """The selected notebooks and tasks. A task about an open page has no counterpart in the app and may not be selected."""
    manifest = json.loads((folder / "manifest.json").read_text())
    books, tasks = defaultdict(dict), []
    ids = set()
    for name, info in manifest["files"].items():
        raw = (folder / "upstream" / name).read_bytes()
        if hashlib.sha256(raw).hexdigest() != info["selected_sha256"]:
            raise ValueError(f"Selected fixture checksum mismatch for {name}")
        for line in raw.splitlines():
            row = json.loads(line)
            if row["language"] != "en":
                raise ValueError("Only English rows belong to this evaluation")
            if name.startswith("notebooks-"):
                book = books[row["notebook"]]
                if row["path"] in book:
                    raise ValueError(f"Duplicate note {row['path']}")
                book[row["path"]] = row["text"]
            else:
                if row["id"] in ids:
                    raise ValueError(f"Duplicate task {row['id']}")
                if row.get("page"):
                    raise ValueError(f"{row['id']} depends on an open page")
                ids.add(row["id"])
                tasks.append(row)
    return books, tasks


def tool_name(call, session):
    parts = call.split()
    verb, name = (parts + ["", ""])[:2]
    journal = re.fullmatch(r"journals-\d{4}-\d{2}-\d{2}\.md", name)
    if verb == "make" and journal:
        return "append_to_journal"
    if verb == "append" or (verb == "insert" and len(parts) == 3 and session.store.exists(name)
                             and parts[2] == str(len(session.store.lines(name)))):
        return "append_to_journal" if journal else "append_to_page"
    return {"read": "read_page", "search": "search_notes", "make": "write_page", "write": "write_page",
            "replace": "update_block", "insert": "update_block"}.get(verb, verb or "(empty)")


def environment(task, book, adapter):
    files = {alias: book[path] for alias, path in paths_for(book).items()}
    session = Session(files, datetime.fromisoformat(task["now"]), tool_note=adapter.tool_note)
    opening = session.open()
    adapter.start(opening, {})
    history = task.get("messages") or [{"role": "user", "content": task["ask"]}]
    for i, message in enumerate(history):
        content = message["content"]
        if i == len(history) - 1:
            if message["role"] != "user":
                raise ValueError("The conversation must end in a user turn")
            adapter.turns = list(session.turns)
            return session, session.user(content)
        if message["role"] == "user":
            session.user(content)
        else:
            session.echo(SUPPLIED_REPLY_THOUGHT, plain(content))      # an answer the benchmark supplies still opens with a thought


def play(task, book, adapter):
    session, user = environment(task, book, adapter)
    before = session.store.snapshot()
    tools, calls, answer, error = [], [], "", ""
    try:
        action = adapter.message("user", user, 0)
        for step in range(ROUNDS):
            if action.kind == "echo":
                answer = action.text.strip()
                session.echo(action.thinking, answer)
                break
            tools.append(tool_name(action.call, session))
            calls.append(action.call)
            result = session.call(action.thinking, action.call, action.body)
            if step + 1 < ROUNDS:
                action = adapter.result(result)
        else:
            error = f"Assistant reached the {ROUNDS}-round limit"
    except AdapterError as exc:
        if str(exc) != "the conversation outgrew the model's context window":
            raise  # Transport and provisioning errors invalidate the run.
        error = str(exc)
    # Grounding uses what Mark saw before its final reply, excluding model thinking.
    visible = session.turns[:-1] if answer else session.turns
    messages = [{"role": t.role, "content": t.text if t.call is None else t.call + "\n" + (t.body or "")}
                for t in visible]
    return dict(answer=answer, error=error, before=before, after=session.store.snapshot(), tools=tools,
                request={"system": "", "messages": messages}, native_calls=calls, original_paths=paths_for(book))


def grading_input(task, outcome):
    # The reverse path map belongs exclusively to grading; unseen target names never enter the prompt.
    expect = json.loads(task["expect"])
    if task["id"] == "work-en/wifi-password":
        expect["answer"]["anyOf"][0].extend(["password isn't there", "password is not there"])
    expected = []
    for f in expect.get("files", []):
        expected.extend(f["path"] if isinstance(f["path"], list) else [f["path"]])
    aliases = paths_for(expected)
    for name, path in outcome["original_paths"].items():
        if aliases.setdefault(name, path) != path:
            raise ValueError(f"Ambiguous grading path {path}")
    def restore(files):
        return {aliases.get(name, name): text for name, text in files.items()}
    return dict(id=task["id"], category=task["category"], expect=expect, answer=outcome["answer"],
                error=outcome["error"], before=restore(outcome["before"]), after=restore(outcome["after"]),
                tools=outcome["tools"], request=outcome["request"])
