"""Run Mark-Ex against a model and score it.

    python3 run.py --model solution     each test's scripted answer, which must score 100
    python3 run.py --model nothing      a run that does nothing, which must score 0
    python3 run.py --model mark:MODEL --base-url https://HOST/v1 --out DIR
    python3 run.py --model replay:DIR --out DIR2      score a saved run again, with no model

This is Mark-Ex's own runner. It uses Mark's harness (`mark/harness`: the
files, the tools, the conversation format) and the adapter that talks to a
model in Mark's format (`mark/adapters`). The checks are Mark-Ex's own, in
`scoring.py`. It shares no code with the main benchmark.

A test is a notebook to start from, a clock, and a list of user messages.
Each message has checks. A check is a main check or a guard ("nothing else
changed", "at most 6 calls"). A guard passes by itself when a model does
nothing, so guards only earn points in a step where at least one main check
passed. A test's score is the weighted share of its checks that passed, from
0 to 100, and a run's score is the average over its tests.
"""

from __future__ import annotations

import argparse
import json
import sys
import time
import traceback
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime, timedelta
from pathlib import Path

HERE = Path(__file__).resolve().parent


import scoring                                              # noqa: E402
from mark.adapters.base import Action, Adapter, AdapterError    # noqa: E402
from mark.adapters.scripted import ScriptedAdapter          # noqa: E402
from mark.harness import Session                            # noqa: E402
from mark.harness.session import CUT_SHORT_THOUGHT          # noqa: E402

MAX_TURNS_PER_STEP = 60     # a backstop, well above the harness's own cap of 20 calls
CAPPED_TRIES = 3            # refused calls allowed past that cap before the step is ended


# ---- a saved run, played back -------------------------------------------------------


class Replayed(Adapter):
    """Plays back the calls and replies of a saved run, so it can be scored
    again after a check changed, with no model and no cost. That is only
    right while the conversation is the same: the same notebook at the start
    and the same messages. A test whose messages changed needs a real run."""

    _runs: dict[str, dict] = {}

    def __init__(self, folder: str):
        super().__init__()
        if folder not in self._runs:
            saved = json.loads((Path(folder) / "results.json").read_text())
            self._runs[folder] = {r["id"]: r for r in saved}
        self.saved = self._runs[folder]
        self.name = "replay"
        self.steps: list[dict] = []
        self.queue: list[Action] = []
        self.seen: set[int] = set()

    def start(self, opening: str, test: dict) -> None:
        run = self.saved.get(test["id"])
        if run is None:
            raise AdapterError("the saved run does not have this test")
        self.name = run.get("model", "replay")
        self.steps = run["steps"]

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
            return Action("echo", text="?")     # the question itself was not saved, only that it came
        return self.queue.pop(0)

    def result(self, text: str) -> Action:
        if not self.queue:
            raise AdapterError("the saved run has no more turns for this step")
        return self.queue.pop(0)


# ---- one test ---------------------------------------------------------------------


def score_step(record: scoring.StepRecord, step: dict, index: int, broken: bool) -> tuple[list[dict], list[str]]:
    outcomes, errors = [], []
    for check in step.get("checks", []):
        try:
            passed = (not broken) and scoring.evaluate(record, check)
        except Exception as e:   # noqa: BLE001 - a broken check is a failed check, and is reported
            passed = False
            errors.append(f" [check error in step {index + 1}: {e}]")
        outcomes.append({"type": check["type"], "desc": check.get("desc", check["type"]),
                         "w": float(check.get("w", 1)), "guard": bool(check.get("guard")),
                         "rule": check.get("rule", "care"), "pass": bool(passed)})
    main = [o for o in outcomes if not o["guard"]]
    if main and not any(o["pass"] for o in main):
        for o in outcomes:
            if o["guard"] and o["pass"]:
                o["pass"] = False
                o["gated"] = True
    return outcomes, errors


def run_test(test: dict, adapter: Adapter) -> dict:
    """Take a model through one test. A failure of the model never raises:
    it is recorded, and the checks that are left count as failed."""
    session = Session(test.get("files", {}), datetime.fromisoformat(test["now"]), tool_note=adapter.tool_note)
    start_files = session.store.snapshot()
    result = {"id": test["id"], "model": adapter.name, "steps": [], "error": None,
              "points": 0.0, "possible": 0.0, "score": 0.0}
    broken = False
    try:
        adapter.start(session.open(), test)
        result["model"] = adapter.name      # a played-back run takes the name of the model it was saved from
    except Exception as e:   # noqa: BLE001 - any failure here ends the test
        result["error"] = f"{type(e).__name__}: {e}"
        broken = True

    for index, step in enumerate(test["steps"]):
        before = session.store.snapshot()
        calls: list[dict] = []
        reply = ""
        asked = False
        asked_first = False     # the question came before any file was changed
        capped_before = session.capped
        session.capped = False
        if not broken:
            try:
                when = datetime.fromisoformat(step["when"]) if step.get("when") else session.now
                action = adapter.message("user", session.user(step["text"], when), index)
                refused = 0
                for _ in range(MAX_TURNS_PER_STEP):
                    if action.kind == "call":
                        out = session.call(action.thinking, action.call, action.body)
                        last = session.results[-1]
                        calls.append({"call": action.call, "body": action.body, "result": out,
                                      "ok": last.ok, "tool": last.tool})
                        if session.capped:
                            refused += 1
                            if refused >= CAPPED_TRIES:
                                session.echo(CUT_SHORT_THOUGHT, "")
                                break
                        action = adapter.result(out)
                        continue
                    session.echo(action.thinking, action.text)
                    reply = action.text
                    if step.get("if_asked") and not asked and scoring.asks(reply):
                        # A fair question back is answered once, and the step carries on.
                        asked = True
                        asked_first = session.store.snapshot() == before
                        text = session.user(step["if_asked"], session.now + timedelta(minutes=1))
                        action = adapter.message("user", text, index)
                        continue
                    break
                else:
                    session.echo(CUT_SHORT_THOUGHT, "")
            except AdapterError as e:
                result["error"] = f"step {index + 1}: {e}"
                broken = True
            except Exception as e:   # noqa: BLE001
                result["error"] = f"step {index + 1}: {type(e).__name__}: {e}\n{traceback.format_exc(limit=3)}"
                broken = True

        record = scoring.StepRecord(before, session.store.snapshot(), calls, reply, capped=session.capped,
                                    start=start_files, asked=asked_first)
        session.capped = session.capped or capped_before
        outcomes, errors = score_step(record, step, index, broken)
        if errors:
            result["error"] = (result["error"] or "") + "".join(errors)
        for o in outcomes:
            result["possible"] += o["w"]
            result["points"] += o["w"] if o["pass"] else 0.0
        result["steps"].append({"rule": step.get("rule"), "level": step.get("level"), "asked": asked,
                                "reply": reply, "calls": calls, "checks": outcomes})

    if result["possible"]:
        result["score"] = round(100.0 * result["points"] / result["possible"], 2)
    result["transcript"] = session.transcript()
    result["usage"] = adapter.usage.as_dict()
    return result


# ---- a whole run -------------------------------------------------------------------


def _share(points: float, possible: float) -> float:
    return round(100.0 * points / possible, 1) if possible else 0.0


def summarize(results: list[dict], tests: dict[str, dict]) -> dict:
    by_rule: dict[str, list[float]] = defaultdict(lambda: [0.0, 0.0, 0])
    for res in results:
        for step in res["steps"]:
            for c in step["checks"]:
                tally = by_rule[c["rule"]]
                tally[0] += c["w"] if c["pass"] else 0.0
                tally[1] += c["w"]
                tally[2] += 1
    scores = {res["id"]: res["score"] for res in results}
    groups = {"empty": [], "in use": []}
    for name, score in scores.items():
        groups["empty" if tests[name]["plan"].get("starts_empty") else "in use"].append(score)
    usage: dict[str, int] = defaultdict(int)
    for res in results:
        for k, v in (res.get("usage") or {}).items():
            usage[k] += v
    n = len(results)
    return {
        "tests": n,
        "score": round(sum(scores.values()) / n, 2) if n else 0.0,
        "perfect": sum(s >= 99.999 for s in scores.values()),
        "errors": [(res["id"], res["error"]) for res in results if res.get("error")],
        "by_rule": {rule: {"score": _share(p, q), "checks": k} for rule, (p, q, k) in sorted(by_rule.items())},
        "by_start": {name: {"tests": len(g), "score": round(sum(g) / len(g), 2) if g else 0.0}
                     for name, g in groups.items()},
        "test_scores": sorted(scores.items(), key=lambda kv: (kv[1], kv[0])),
        "usage": dict(usage),
    }


def report(summary: dict, results: list[dict], tests: dict[str, dict], model: str, rules: dict[str, str]) -> str:
    out = [f"# Mark-Ex: {model}", "",
           f"- Tests: {summary['tests']}",
           f"- Score: {summary['score']} out of 100 (the average over the tests)",
           f"- Perfect tests: {summary['perfect']}",
           f"- Tests that hit an error: {len(summary['errors'])}", "",
           "| Notebook at the start | Tests | Score |", "|---|---:|---:|"]
    for name, row in summary["by_start"].items():
        out.append(f"| {name} | {row['tests']} | {row['score']} |")
    out += ["", "## By rule", "", "The share of each rule's checks that passed, by weight, lowest first.", "",
            "| Rule | Score | Checks | What it asks |", "|---|---:|---:|---|"]
    for rule, row in sorted(summary["by_rule"].items(), key=lambda kv: kv[1]["score"]):
        out.append(f"| {rule} | {row['score']} | {row['checks']} | {rules.get(rule, '')} |")
    out += ["", "## By test", "", "| Test | Score | What it is | Checks that failed |", "|---|---:|---|---|"]
    by_id = {res["id"]: res for res in results}
    for name, score in summary["test_scores"]:
        failed = [c["desc"] for step in by_id[name]["steps"] for c in step["checks"] if not c["pass"]]
        shown = "; ".join(failed[:4]) + (f"; and {len(failed) - 4} more" if len(failed) > 4 else "")
        out.append(f"| {name} | {score:.1f} | {tests[name]['plan']['title']} | {shown} |")
    if summary["errors"]:
        out += ["", "## Errors", ""] + [f"- `{i}`: {str(e).splitlines()[0][:200]}" for i, e in summary["errors"]]
    return "\n".join(out) + "\n"


def make_adapter(model: str, args) -> Adapter:
    if model in ("solution", "nothing"):
        return ScriptedAdapter(model)
    if model.startswith("replay:"):
        return Replayed(model.split(":", 1)[1])
    if model.startswith("mark:"):
        from mark.adapters.mark_native import NativeAdapter
        if not args.base_url:
            raise SystemExit("a mark: model needs --base-url, the address of the endpoint ending in /v1")
        return NativeAdapter(model.split(":", 1)[1], base_url=args.base_url, key_file=args.key_file,
                             temperature=args.temperature, max_tokens=args.max_tokens, tool_note=False)
    raise SystemExit(f"unknown model: {model}")


def load_tests(folder: Path, only: list[str] | None = None) -> list[dict]:
    tests = [json.loads(f.read_text()) for f in sorted(folder.glob("mex-*.json"))]
    if only:
        tests = [t for t in tests if any(t["id"] == o or t["id"].endswith(o) for o in only)]
    return tests


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--tests", type=Path, default=HERE / "tests")
    ap.add_argument("--model", required=True)
    ap.add_argument("--base-url")
    ap.add_argument("--out", type=Path, help="folder for the results (default: nothing is written)")
    ap.add_argument("--only", nargs="*", help="run only these tests")
    ap.add_argument("--workers", type=int, default=1)
    ap.add_argument("--temperature", type=float, default=0.0)
    ap.add_argument("--max-tokens", type=int, default=1500)
    ap.add_argument("--key-file", type=Path)
    ap.add_argument("--quiet", action="store_true")
    args = ap.parse_args(argv)

    tests = load_tests(args.tests, args.only)
    if not tests:
        print("no tests found", file=sys.stderr)
        return 2
    if args.out and (args.out / "results.json").exists():
        print(f"{args.out} already holds the results of a run. Choose another folder.", file=sys.stderr)
        return 2
    rules_file = args.tests.parent / "rules.json"
    rules = json.loads(rules_file.read_text()) if rules_file.exists() else {}
    by_id = {t["id"]: t for t in tests}
    started = time.time()
    results: list[dict] = []
    with ThreadPoolExecutor(max_workers=max(1, args.workers)) as pool:
        futures = [pool.submit(lambda t=t: run_test(t, make_adapter(args.model, args))) for t in tests]
        for done, fut in enumerate(as_completed(futures), 1):
            res = fut.result()
            results.append(res)
            if not args.quiet:
                print(f"[{done}/{len(tests)}] {res['id']}  {res['score']:6.1f}{'  ERROR' if res.get('error') else ''}",
                      flush=True)
    results.sort(key=lambda r: r["id"])
    summary = summarize(results, by_id)
    summary["seconds"] = round(time.time() - started, 1)
    served = args.model
    if args.model.startswith("replay:") and results:
        served = results[0]["model"].removeprefix("mark:") + ", scored again from the saved run in " + Path(args.model[7:]).name
    summary["model"] = served
    text = report(summary, results, by_id, served, rules)
    if args.out:
        (args.out / "transcripts").mkdir(parents=True, exist_ok=True)
        (args.out / "results.json").write_text(json.dumps(results, indent=1, ensure_ascii=False))
        (args.out / "summary.json").write_text(json.dumps(summary, indent=1))
        (args.out / "report.md").write_text(text)
        for res in results:
            (args.out / "transcripts" / f"{res['id']}.txt").write_text(res.get("transcript", ""))
    print(f"\n{len(results)} tests, score {summary['score']}, {summary['perfect']} perfect, "
          f"{len(summary['errors'])} errors, {summary['seconds']}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
