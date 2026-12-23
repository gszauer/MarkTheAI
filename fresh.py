"""Recreate the sealed English selection in memory from the published dataset."""
from collections import defaultdict
import hashlib
import json
from pathlib import Path
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parent
REVISION = "da89019a1d3a25b54cc6a3463d800c110450a08c"
ORIGIN = "https://huggingface.co/datasets/janusz-bit/brulion-assistant-tasks/resolve/" + REVISION + "/data/"


def kind(row):
    return row["id"].split("/")[1].rsplit("-", 1)[0]


def english(name, manifest):
    with urlopen(ORIGIN + name, timeout=90) as response:
        raw = response.read()
    if hashlib.sha256(raw).hexdigest() != manifest[name]["source_sha256"]:
        raise ValueError("Brulion upstream checksum mismatch")
    for line in raw.splitlines(keepends=True):
        row = json.loads(line)
        if row["language"] == "en":
            yield line, row


def eligible(row, allowed, text):
    spec = json.dumps([row["expect"], row["answers"], row["solution"]], ensure_ascii=False)
    messages = row["messages"]
    if isinstance(messages, str):
        messages = json.loads(messages)
    request = (row["ask"] or "") + " ".join(m.get("content") or "" for m in messages or [] if m.get("role") == "user")
    category = row["category"]
    expectation = row["expect"]
    if category == "journal" and "swim" in expectation.lower() and "swam" not in expectation.lower():
        return False
    if kind(row) == "rent" or kind(row) not in allowed or "[[" in request or row.get("page"):
        return False
    if category in ("no_tool", "decline") or row["answers"] or "⏰" in expectation:
        return False
    if any(marker in spec for marker in ("[/]", "[-]", '\\"doing\\"', '"doing"', "cancelled")):
        return False
    return not (kind(row) == "count" and ("[/]" in text or "[-]" in text))


def load_fresh(*, development=False):
    """Use development=True to check the same algorithm against the open development split."""
    if development:
        manifest = json.loads((ROOT / "dev/manifest.json").read_text())["files"]
    else:
        manifest = json.loads((ROOT / "fresh-checksums.json").read_text())
    task_file, note_file = "tasks-sft.jsonl", "notebooks-sft.jsonl"
    tasks = list(english(task_file, manifest))
    allowed = {kind(json.loads(line)) for line in (ROOT / "upstream/tasks-test.jsonl").read_bytes().splitlines()}
    start = 10 if development else 0
    names = sorted({r["notebook"] for _, r in tasks},
                   key=lambda name: hashlib.sha256(("fresh-1 " + name).encode()).hexdigest())[start:start+10]
    books, texts, selected = defaultdict(dict), defaultdict(str), []
    hashes = {name: hashlib.sha256() for name in manifest}
    for raw, row in english(note_file, manifest):
        name = row["notebook"]
        if name in names:
            hashes[note_file].update(raw)
            texts[name] += row["text"] + "\n"
            books[name][row["path"]] = row["text"]
    for raw, row in tasks:
        name = row["notebook"]
        if name in names and eligible(row, allowed, texts[name]):
            hashes[task_file].update(raw)
            selected.append(row)
    if len(selected) != manifest[task_file]["rows"] or len(books) != 10:
        raise ValueError("Brulion selection size mismatch")
    if any(digest.hexdigest() != manifest[name]["selected_sha256"] for name, digest in hashes.items()):
        raise ValueError("Brulion selection checksum mismatch")
    return books, selected


if __name__ == "__main__":
    for dev in (True, False):
        books, tasks = load_fresh(development=dev)
        print("Development" if dev else "Fresh", len(books), "notebooks,", len(tasks), "tasks, checksums match")
