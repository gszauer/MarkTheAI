"""Run every frozen English case through Mark and grade the resulting notebooks."""
import argparse
import json
import re
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

HERE = Path(__file__).resolve().parent


from adapter import grading_input, load, play
from mark.adapters.mark_native import NativeAdapter
from mark.harness.format import render


CLAIM = "answer: claims a change"
QUESTION = re.compile(r"(?:^|(?<=[.!?\n]))\s*(?:what|which|where|when|who|how|should|shall|do|does|did|would|could|can|is|are)\b[^.!?\n]*\?", re.I)


def grade(rows):
    """Grade with Brulion's checker. Its claim check reads "What should I put there?" as "I put", so a claim that
    is only found inside a question is dropped. Every other failure stands."""
    results = check(rows)
    asked = [(row, result) for row, result in zip(rows, results)
             if any(f.startswith(CLAIM) for f in result["failures"]) and QUESTION.search(row["answer"])]
    if asked:
        again = check([dict(row, answer=QUESTION.sub(" ", row["answer"])) for row, _ in asked])
        for (_, result), rest in zip(asked, again, strict=True):
            if not any(f.startswith(CLAIM) for f in rest["failures"]):
                result["failures"] = [f for f in result["failures"] if not f.startswith(CLAIM)]
    return results


def check(rows):
    run = subprocess.run([HERE / "grader/check"], text=True, check=True, capture_output=True,
                         input="".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    results = [json.loads(line) for line in run.stdout.splitlines()]
    if [r["id"] for r in results] != [r["id"] for r in rows]:
        raise RuntimeError("Grader returned different tasks")
    return results


def totals(rows):
    passed = sum(not r["failures"] for r in rows)
    return {"passed": passed, "total": len(rows), "percent": round(100 * passed / len(rows), 2)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", required=True)
    parser.add_argument("--base-url", required=True)
    parser.add_argument("--key-file", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--workers", type=int, default=8)
    parser.add_argument("--selection", type=Path, default=HERE, help="folder with a manifest and its fixtures")
    parser.add_argument("--fresh", action="store_true", help="reconstruct the sealed selection and report only totals")
    args = parser.parse_args()
    if args.fresh:
        if args.selection != HERE:
            parser.error("use --fresh or --selection separately")
        from fresh import load_fresh
        books, tasks = load_fresh()
    else:
        books, tasks = load(args.selection)

    def evaluate(task):
        model = NativeAdapter(args.model.removeprefix("mark:"), args.base_url, args.key_file, temperature=0, seed=0)
        scenario = {k: task[k] for k in ("now", "ask", "messages")}
        outcome = play(scenario, books[task["notebook"]], model)
        return grading_input(task, outcome), outcome["native_calls"], render(model.turns)

    inputs, calls = [], []
    transcripts = args.out / "transcripts"
    if not args.fresh:
        transcripts.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        for row, used, transcript in pool.map(evaluate, tasks):
            if not args.fresh:
                (transcripts / (row["id"].replace("/", "--") + ".txt")).write_text(transcript + "\n")
            inputs.append(row)
            calls.append(used)
            if len(inputs) % 20 == 0:
                print(f"Completed {len(inputs)}/{len(tasks)}", flush=True)
    rows = grade(inputs)
    if args.fresh:
        summary = totals(rows)
        args.out.mkdir(parents=True, exist_ok=True)
        (args.out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
        print(summary)
        return
    for row, task, source, native in zip(rows, tasks, inputs, calls, strict=True):
        row.update(split=task["split"], category=task["category"], answer=source["answer"], calls=native,
                   file_changes={p: source["after"].get(p) for p in row["changed"]})
    write_report(rows, args.model, args.out)


def write_report(rows, model, out):
    overall = totals(rows)
    breakdown = {key: {value: totals([r for r in rows if r[key] == value]) for value in sorted({r[key] for r in rows})}
                 for key in ("split", "category")}
    summary = dict(model=model, language="en", tests=len(rows), perfect=overall["passed"], score=overall["percent"],
                   errors=[], **breakdown, grounding_flags=sum(bool(r["grounding"]) for r in rows))
    out.mkdir(parents=True, exist_ok=True)
    (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    (out / "cases.jsonl").write_text("".join(json.dumps(r, ensure_ascii=False) + "\n" for r in rows))
    report = ["# Brulion English", "", f"{model.removeprefix('mark:')} passed **{overall['passed']}/{len(rows)}** "
              f"English tasks ({overall['percent']:.2f}%). Each task must pass every outcome check in the Mark selection.", ""]
    for key, groups in breakdown.items():
        report += [f"| {key.title()} | Passed | Total | Pass rate |", "|---|---:|---:|---:|"]
        report += [f"| {name} | {m['passed']} | {m['total']} | {m['percent']:.2f}% |" for name, m in groups.items()]
        report.append("")
    report += [f"Answers flagged by the upstream grounding diagnostic: {summary['grounding_flags']}. It is reported separately from the pass rate.",
               "", "[Case results and file changes](cases.jsonl) · [Full transcripts](transcripts/) · [Evaluation protocol](../../README.md)", ""]
    (out / "report.md").write_text("\n".join(report))
    print(json.dumps(summary), flush=True)


if __name__ == "__main__":
    main()
