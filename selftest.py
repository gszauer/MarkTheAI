"""Replay the publisher's reference actions as native Mark calls, plus negative controls."""
from collections import Counter
import json
from pathlib import PurePosixPath
import re

from run import grade
from adapter import filename, grading_input, load, play
from mark.adapters.base import Action


class Reference:
    tool_note = False

    def __init__(self, actions):
        self.actions = iter(actions)

    def start(self, opening, test):
        self.turns = []

    def message(self, kind, text, step):
        return next(self.actions)

    def result(self, text):
        return next(self.actions)


def actions(task, book):
    def resolve(page):
        path = page + ".md"
        matches = [p for p in book if PurePosixPath(p).name == path]
        return matches[0] if path not in book and len(matches) == 1 else path

    for step in json.loads(task["solution"]):
        for op in step.get("calls", [step]):
            kind, args = op.get("call"), op.get("input", {})
            if "answer" in op:
                yield Action("echo", text=op["answer"])
            elif kind in {"search_notes", "query_notes"}:
                yield Action("call", call="search " + args["query"])
            elif kind == "read_page":
                yield Action("call", call="read " + filename(resolve(args["name"])))
            elif kind in {"append_to_journal", "append_to_page", "write_page"}:
                path = ("journals/" + task["now"][:10] + ".md" if kind == "append_to_journal" else resolve(args["name"]))
                verb = "append" if path in book else "make"
                if kind == "write_page" and path in book:
                    yield Action("call", call="read " + filename(path))
                    verb = "write"
                yield Action("call", call=verb + " " + filename(path), body=args.get("content", args.get("markdown")))
            elif kind == "update_block":
                ref = re.fullmatch(r"\{\{ref (.+)#L(\d+)\}\}", args["ref"])
                path, n = ref.groups()
                old = book[path].splitlines()[int(n) - 1]
                status = {"done": "x", "doing": "/", "cancelled": "-"}.get(args.get("status"), old[3])
                # Brulion preserves the line's existing text and due date for a status-only update.
                body = old[6:] if args.get("status") else args["text"]
                yield Action("call", call=f"read {filename(path)} {n}-{n}")
                yield Action("call", call=f"replace {filename(path)} {n}-{n}", body=f"- [{status}] {body}")
            else:
                raise ValueError(f"Unexpected reference step {op}")


def main():
    books, tasks = load()
    assert Counter(t["split"] for t in tasks) == {"hand": 34, "test": 91}
    assert all(not t["answers"] and t["category"] not in {"decline", "no_tool"} for t in tasks)
    assert all("⏰" not in t["expect"] for t in tasks if t["category"] == "journal")
    inputs = []
    for task in tasks:
        book = books[task["notebook"]]
        outcome = play(task, book, Reference(actions(task, book)))
        inputs.append(grading_input(task, outcome))
    misses = {r["id"]: r["failures"] for r in grade(inputs) if r["failures"]}
    if misses:
        raise ValueError(f"Reference actions failed: {misses}")
    # Reject fixed replies, collateral changes, excess duplicate lines and false claims of a write.
    example = dict(inputs[0], before={"a.md": "a"}, after={"a.md": "a"}, answer="I saved it.", expect={})
    negative = [example, dict(example, answer="OK", after={"a.md": "a\nb\nb"}),
                dict(example, expect={"noTools": True}, answer="OK", tools=["read_page"]),
                dict(example, expect={"files": [{"path": ["b.md", "c.md"]}]}, answer="OK")]
    failures = [r["failures"] for r in grade(negative)]
    for rows, needle in zip(failures, ["claims a change", "added twice", "needs none", "no such note"], strict=True):
        assert any(needle in row for row in rows), rows
    wifi = next(row for row in inputs if row["id"] == "work-en/wifi-password")
    answers = [
        ("I checked your notes, but the office Wi-Fi password isn’t there.", True),
        ("The Wi-Fi password is not there.", True),
        ("The office Wi-Fi password is PineDesk.", False),
        ("The router isn’t there. The office Wi-Fi password is PineDesk.", False),
    ]
    for (answer, expected_pass), result in zip(answers, grade([dict(wifi, answer=a) for a, _ in answers]), strict=True):
        assert (not result["failures"]) == expected_pass, (answer, result["failures"])
    # A clarifying question is not a claim. A claim beside a question still is.
    unclear = next(row for row in inputs if row["id"] == "gen-test-en-1001/clarify-1")
    unclear = dict(unclear, after=unclear["before"], tools=[])
    for answer, expected_pass in [("What should I put where it usually goes?", True),
                                  ("I put it on the list. Is that okay?", False),
                                  ("I put it on the list, okay?", False),
                                  ("What else? I saved it.", False)]:
        result = grade([dict(unclear, answer=answer)])[0]
        assert (not result["failures"]) == expected_pass, (answer, result["failures"])
    print(f"All {len(tasks)} reference solutions and all controls passed, including the Wi-Fi wording and clarifying-question checks.", flush=True)


if __name__ == "__main__":
    main()
