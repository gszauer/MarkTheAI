"""Run one test: take a model through the conversation, then score it.

A test is a set of starting files, a clock and a list of steps. Each step is
one user message or harness kick, with the checks that say whether the model
handled it. The score is the weighted share of checks that passed, 0 to 100.
"""

from __future__ import annotations

import traceback
from datetime import datetime, timedelta

from ..adapters.base import Adapter, AdapterError
from ..harness import Session
from ..harness.session import CUT_SHORT_THOUGHT
from .checks import StepRecord, asks, offers, evaluate

MAX_TURNS_PER_STEP = 60   # a backstop, well above the call cap
CAPPED_TRIES = 3          # refused calls allowed past the cap before the step is ended


def _when(value: str) -> datetime:
    return datetime.fromisoformat(value)


def score_record(record: StepRecord, step: dict, index: int, *, broken: bool = False):
    """Evaluate a recorded step with the benchmark's ordinary guard-credit rule."""
    outcomes = []
    errors = []
    for check in step.get("checks", []):
        try:
            passed = (not broken) and evaluate(record, check)
        except Exception as e:   # noqa: BLE001 - a broken check is a failed check, and is reported
            passed = False
            errors.append(f" [check error in step {index + 1}: {e}]")
        outcomes.append({
            "type": check["type"], "desc": check.get("desc", check["type"]),
            "w": float(check.get("w", 1)), "guard": bool(check.get("guard")),
            "pass": bool(passed), "skills": check.get("skills", step.get("skills", [])),
            "tools": check.get("tools", step.get("tools", [])),
        })
    # A guard check ("nothing else changed", "at most 6 calls") passes on
    # its own when a model does nothing at all. So guards only earn points
    # when the step's main work was done: at least one ordinary check
    # passed. A step made only of guards, such as small talk where the
    # right move is to save nothing, is scored as it stands.
    main = [o for o in outcomes if not o["guard"]]
    if main and not any(o["pass"] for o in main):
        for o in outcomes:
            if o["guard"] and o["pass"]:
                o["pass"] = False
                o["gated"] = True
    return outcomes, errors


def run_test(test: dict, adapter: Adapter, *, continued_session: Session | None = None, observe_step=None) -> dict:
    """Returns a result dict. It never raises for a model failure: an error
    is recorded and the remaining checks count as failed."""
    session = continued_session if continued_session is not None else Session(test.get("files", {}), _when(test["now"]), tool_note=adapter.tool_note)
    start_files = session.store.snapshot()
    result = {
        "id": test["id"], "model": adapter.name, "steps": [], "error": None,
        "points": 0.0, "possible": 0.0, "score": 0.0,
    }
    broken = False
    try:
        if continued_session is None:
            adapter.start(session.open(), test)
    except Exception as e:   # noqa: BLE001 - any failure here ends the test
        result["error"] = f"{type(e).__name__}: {e}"
        broken = True

    for index, step in enumerate(test["steps"]):
        for change in step.get("outside", []):
            if "write" in change:
                session.outside_write(change["write"]["file"], change["write"]["text"])
            elif "delete" in change:
                session.outside_delete(change["delete"])
        before = session.store.snapshot()
        calls: list[dict] = []
        reply = ""
        asked = False
        asked_first = False   # the question came before any file was changed
        capped_before = session.capped
        session.capped = False

        if not broken:
            try:
                when = _when(step["when"]) if step.get("when") else session.now
                if step.get("kind", "user") == "kick":
                    text = session.kick(step["text"], when)
                    action = adapter.message("kick", text, index)
                else:
                    text = session.user(step["text"], when)
                    action = adapter.message("user", text, index)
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
                    if step.get("if_asked") and not asked and (asks(reply) or (step.get("offer") and offers(reply))):
                        # The model asked a fair question, so the scripted
                        # user answers it once and the step carries on. In a
                        # step marked "offer", an offer that leaves the choice
                        # to the user ("I can write it down if you'd like")
                        # is answered the same way.
                        asked = True
                        asked_first = session.store.snapshot() == before
                        when = session.now + timedelta(minutes=1)
                        text = session.user(step["if_asked"], when)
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

        record = StepRecord(before, session.store.snapshot(), calls, reply,
                            capped=session.capped, start=start_files, asked=asked_first)
        session.capped = session.capped or capped_before
        if observe_step is not None:
            observe_step(index, record)
        outcomes, errors = score_record(record, step, index, broken=broken)
        if errors:
            result["error"] = (result["error"] or "") + "".join(errors)
        for o in outcomes:
            result["possible"] += o["w"]
            result["points"] += o["w"] if o["pass"] else 0.0
        result["steps"].append({
            "block": step.get("block"), "level": step.get("level"), "asked": asked,
            "reply": reply, "calls": calls, "checks": outcomes,
        })

    if result["possible"]:
        result["score"] = round(100.0 * result["points"] / result["possible"], 2)
    result["transcript"] = session.transcript()
    result["usage"] = adapter.usage.as_dict()
    return result
