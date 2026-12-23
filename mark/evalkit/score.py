"""Turn a pile of test results into scores and a readable report.

One run gives several views of the same checks: by test, by skill, by tool,
by directness level and by building block. A score for a group is the
weighted share of the checks in that group that passed.
"""

from __future__ import annotations

from collections import defaultdict

# Prices for cost estimates, in dollars per million tokens: (input, cached input, output).
# Dollars per million tokens: fresh input, input read from a cache, output,
# and, where it is billed apart, input written to a cache.
PRICES = {
    "gpt-6.2-sol": (2.00, 0.10, 10.00),
    "claude-opus-5-5": (4.00, 0.20, 20.00, 5.00),
    "claude-sonnet-5-5": (2.00, 0.10, 10.00, 2.50),
}


class Tally:
    def __init__(self):
        self.points = 0.0
        self.possible = 0.0
        self.checks = 0

    def add(self, weight: float, passed: bool) -> None:
        self.possible += weight
        self.points += weight if passed else 0.0
        self.checks += 1

    @property
    def score(self) -> float:
        return round(100.0 * self.points / self.possible, 1) if self.possible else 0.0


def summarize(results: list[dict], tests: dict[str, dict] | None = None) -> dict:
    """`tests` maps test id to the test, for the plan fields (trap, topic...)."""
    tests = tests or {}
    overall = Tally()
    by = {k: defaultdict(Tally) for k in ("skill", "tool", "level", "block", "trap", "steps")}
    test_scores = []
    errors = []
    usage = defaultdict(int)

    for res in results:
        test_scores.append((res["id"], res["score"]))
        if res.get("error"):
            errors.append((res["id"], res["error"]))
        for k, v in (res.get("usage") or {}).items():
            usage[k] += v
        plan = (tests.get(res["id"]) or {}).get("plan", {})
        n_steps = str(len(res["steps"]))
        for step in res["steps"]:
            for chk in step["checks"]:
                w, ok = chk["w"], chk["pass"]
                overall.add(w, ok)
                for s in chk.get("skills") or []:
                    by["skill"][s].add(w, ok)
                for t in chk.get("tools") or []:
                    by["tool"][t].add(w, ok)
                if step.get("level") is not None:
                    by["level"][str(step["level"])].add(w, ok)
                if step.get("block"):
                    by["block"][step["block"]].add(w, ok)
                by["trap"][plan.get("trap", "none")].add(w, ok)
                by["steps"][n_steps].add(w, ok)

    n = len(test_scores)
    mean = round(sum(s for _, s in test_scores) / n, 1) if n else 0.0
    perfect = sum(1 for _, s in test_scores if s >= 99.999)
    return {
        "tests": n,
        "mean_test_score": mean,
        "weighted_check_score": overall.score,
        "perfect_tests": perfect,
        "errors": errors,
        "usage": dict(usage),
        "by": {k: {name: {"score": t.score, "checks": t.checks} for name, t in sorted(v.items())}
               for k, v in by.items()},
        "test_scores": sorted(test_scores, key=lambda x: x[1]),
    }


def estimate_cost(model: str, usage: dict) -> float | None:
    key = next((k for k in PRICES if k in model), None)
    if key is None or not usage:
        return None
    p_in, p_cached, p_out, *rest = PRICES[key]
    p_write = rest[0] if rest else p_in
    cached = usage.get("cached_tokens", 0)
    written = usage.get("cache_write_tokens", 0)
    fresh = usage.get("input_tokens", 0) - cached - written
    return round((fresh * p_in + cached * p_cached + written * p_write + usage.get("output_tokens", 0) * p_out) / 1e6, 2)


def _table(title: str, rows: dict, label: str) -> list[str]:
    if not rows:
        return []
    out = [f"## {title}", "", f"| {label} | Score | Checks |", "|---|---|---|"]
    for name, row in sorted(rows.items(), key=lambda kv: kv[1]["score"]):
        out.append(f"| {name} | {row['score']} | {row['checks']} |")
    return out + [""]


def report(summary: dict, model: str, title: str = "Results") -> str:
    out = [f"# {title}", "", f"Model: `{model}`", ""]
    out += [
        f"- Tests run: {summary['tests']}",
        f"- Average test score: {summary['mean_test_score']} out of 100",
        f"- Tests with a perfect score: {summary['perfect_tests']}",
        f"- Tests that hit an error: {len(summary['errors'])}",
    ]
    usage = summary.get("usage") or {}
    if usage.get("requests"):
        out.append(f"- Requests: {usage['requests']:,}; input tokens: {usage.get('input_tokens', 0):,}; "
                   f"output tokens: {usage.get('output_tokens', 0):,}")
        cost = estimate_cost(model, usage)
        if cost is not None:
            out.append(f"- Estimated cost: ${cost:.2f}")
    out.append("")
    out += _table("By directness level", summary["by"]["level"], "Level")
    out += _table("By number of steps", summary["by"]["steps"], "Steps")
    out += _table("By skill", summary["by"]["skill"], "Skill")
    out += _table("By tool", summary["by"]["tool"], "Tool")
    out += _table("By trap", summary["by"]["trap"], "Trap")
    out += _table("By building block", summary["by"]["block"], "Block")
    low = [(i, s) for i, s in summary["test_scores"] if s < 99.999][:40]
    if low:
        out += ["## Lowest-scoring tests", "", "| Test | Score |", "|---|---|"]
        out += [f"| {i} | {s} |" for i, s in low] + [""]
    if summary["errors"]:
        out += ["## Errors", ""] + [f"- `{i}`: {str(e).splitlines()[0][:200]}" for i, e in summary["errors"]] + [""]
    return "\n".join(out)
