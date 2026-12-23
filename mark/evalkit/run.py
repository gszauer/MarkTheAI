"""Run a set of tests against a model and write the scores.

    python3 -m mark.evalkit.run --tests tests --model solution
    python3 -m mark.evalkit.run --tests tests --model nothing
    python3 -m mark.evalkit.run --tests tests --model openai:gpt-6.2-sol --workers 8

Models:
    solution            plays each test's scripted correct solution
    nothing             never calls a tool
    openai:<model>      an OpenAI model through the Responses API
    anthropic:<model>   a Claude model through the Messages API (run with .venv/bin/python)
    local:<model>       a model on a local OpenAI-style server (LM Studio, Bionic)
    endpoint:<model>    a model on a rented GPU behind an OpenAI-style address (--base-url)
    mark:<model>        a model trained on Mark's own format, on a rented GPU (--base-url)
    replay:<folder>     plays back a saved run, to score it again after checks changed
"""

from __future__ import annotations

import argparse
import hashlib
import json
import queue
import sys
import time
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

from ..adapters.scripted import ScriptedAdapter
from .runner import run_test
from .score import report, summarize

PARTIAL = "results.partial.jsonl"


def make_adapter(model: str, args, copy: str | None = None):
    """`copy` is the loaded copy of a local model that this test is to use."""
    if model in ("solution", "nothing"):
        return ScriptedAdapter(model)
    if model.startswith("openai:"):
        from ..adapters.openai_responses import OpenAIAdapter
        return OpenAIAdapter(model.split(":", 1)[1], key_file=args.key_file, effort=args.effort)
    if model.startswith("anthropic:"):
        try:
            from ..adapters.anthropic_messages import AnthropicAdapter
        except ImportError:
            raise SystemExit("Claude models need the anthropic package, which is installed in the project's own "
                             "environment. Start the run with .venv/bin/python instead of python3.") from None
        return AnthropicAdapter(model.split(":", 1)[1], key_file=args.key_file, effort=args.effort)
    if model.startswith("replay:"):
        from ..adapters.replay import ReplayAdapter
        return ReplayAdapter(model.split(":", 1)[1])
    if model.startswith("endpoint:"):
        # A rented GPU behind an OpenAI-style address, such as a Hugging Face
        # Inference Endpoint running vLLM. Every request has its own context
        # window there, so tests can run side by side on one copy.
        from ..adapters.openai_chat import ChatAdapter
        if "localhost" in args.base_url:
            raise SystemExit("an endpoint: model needs --base-url, the address of the endpoint ending in /v1")
        name = model.split(":", 1)[1]
        low = name.lower()
        tool_format = args.tool_format or ("llama" if "llama" in low else "gemma4" if "gemma-4" in low
                                           else "granite42" if "granite-4.2" in low else "granite" if "granite-4" in low else "native")
        return ChatAdapter(name, base_url=args.base_url, tool_format=tool_format, temperature=args.temperature,
                           max_tokens=args.max_tokens, key_file=args.key_file, kind="endpoint",
                           repetition_penalty=args.repetition_penalty)
    if model.startswith("mark:"):
        # A model trained on Mark's own format, behind an address that completes text.
        # It gets the conversation as it is, with no prompt about the tools.
        from ..adapters.mark_native import NativeAdapter
        if "localhost" in args.base_url:
            raise SystemExit("a mark: model needs --base-url, the address of the endpoint ending in /v1")
        return NativeAdapter(model.split(":", 1)[1], base_url=args.base_url, key_file=args.key_file,
                             temperature=args.temperature if args.temperature is not None else 0.0, max_tokens=args.max_tokens,
                             tool_note=args.tool_note)
    if model.startswith("local:"):
        from ..adapters.openai_chat import ChatAdapter
        name = model.split(":", 1)[1]
        tool_format = args.tool_format or ("llama" if "llama" in name.lower() else "native")
        return ChatAdapter(copy or name, base_url=args.base_url, tool_format=tool_format,
                           temperature=args.temperature, max_tokens=args.max_tokens, name=name)
    raise SystemExit(f"unknown model: {model}")


def load_tests(path: Path, only: list[str] | None = None, limit: int | None = None) -> list[dict]:
    files = sorted(path.glob("*.json")) if path.is_dir() else [path]
    tests = [json.loads(f.read_text()) for f in files]
    if only:
        tests = [t for t in tests if any(t["id"] == o or t["id"].endswith(o) for o in only)]
    return tests[:limit] if limit else tests


def main(argv=None, *, evaluate=run_test) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--tests", default=Path(__file__).resolve().parents[2] / "tests", type=Path, help="a folder of test files, or one test file")
    ap.add_argument("--model", required=True)
    ap.add_argument("--out", type=Path, help="folder for results (default: no files written)")
    ap.add_argument("--only", nargs="*", help="run only these test ids")
    ap.add_argument("--limit", type=int)
    ap.add_argument("--workers", type=int, default=1)
    ap.add_argument("--effort", default="medium", help="reasoning effort for models that take one")
    ap.add_argument("--key-file", type=Path,
                    help="file containing the API key for your endpoint or provider")
    ap.add_argument("--base-url", default="http://localhost:1234/v1", help="the local server, for local: models")
    ap.add_argument("--tool-format", choices=["native", "llama", "llama-chat", "gemma4", "granite", "granite42"],
                    help="how a local model is told about the tools (default: llama for Llama models, else native)")
    ap.add_argument("--temperature", type=float, help="sampling temperature for a local model")
    ap.add_argument("--sampling-seed", type=int, help="seed a Mark-format draw separately for each test and tool exchange")
    ap.add_argument("--repetition-penalty", type=float,
                    help="for an endpoint: vLLM's repetition penalty. 1.1 matches what LM Studio and Bionic apply by default")
    ap.add_argument("--max-tokens", type=int, default=1500,
                    help="the longest turn a local model may write. A model that thinks first needs more, "
                         "because its thinking counts toward this")
    ap.add_argument("--copies", type=int, default=1,
                    help="for a local model: how many copies of it are loaded, named MODEL-1, MODEL-2 and so on. "
                         "Each copy runs one test at a time, so every test has the whole context window")
    ap.add_argument("--title", default=None)
    ap.add_argument("--quiet", action="store_true")
    ap.add_argument("--tool-note", action=argparse.BooleanOptionalAction, default=None,
                    help="override the checkpoint's default opening for a mark: model")
    ap.add_argument("--force", action="store_true", help="write into a folder that already holds results")
    ap.add_argument("--resume", action="store_true", help="carry on with a run that was interrupted")
    args = ap.parse_args(argv)
    if args.model.startswith(("openai:", "anthropic:")) and not args.key_file:
        ap.error("use --key-file to specify a provider API key file")
    if args.sampling_seed is not None and not args.model.startswith("mark:"):
        ap.error("--sampling-seed requires a Mark-format model")

    # Saved results are the record of a run. Never write over them by accident.
    if args.out and (args.out / "results.json").exists() and not args.force:
        print(f"{args.out} already holds the results of a run. Choose another --out folder, "
              f"or pass --force to replace them.", file=sys.stderr)
        return 2

    tests = load_tests(args.tests, args.only, args.limit)
    if not tests:
        print("no tests found", file=sys.stderr)
        return 2
    by_id = {t["id"]: t for t in tests}
    started = time.time()
    results: list[dict] = []

    # Each finished test is saved at once, one per line, so a long run that
    # is interrupted loses only the tests that were in flight.
    partial = args.out / PARTIAL if args.out else None
    if partial and partial.exists():
        if args.resume:
            saved = [json.loads(line) for line in partial.read_text().splitlines() if line.strip()]
            results = [r for r in saved if r["id"] in by_id]
            finished = {r["id"] for r in results}
            tests = [t for t in tests if t["id"] not in finished]
            print(f"carrying on: {len(results)} tests already done, {len(tests)} to go", flush=True)
        elif args.force:
            partial.unlink()
        else:
            print(f"{args.out} holds an unfinished run. Pass --resume to carry on with it, "
                  f"or --force to start over.", file=sys.stderr)
            return 2
    if args.out:
        args.out.mkdir(parents=True, exist_ok=True)
    already = len(results)

    # Tests that run at the same time on one loaded copy of a local model
    # share its context window and can run each other out of room. So a
    # local model runs one test per copy, and each test borrows a copy.
    copies: queue.Queue | None = None
    if args.model.startswith("local:"):
        name = args.model.split(":", 1)[1]
        copies = queue.Queue()
        for i in range(max(1, args.copies)):
            copies.put(f"{name}-{i + 1}" if args.copies > 1 else name)
        args.workers = max(1, args.copies)

    def one(test):
        if copies is None:
            adapter = make_adapter(args.model, args)
            if args.sampling_seed is not None:
                key = f"{args.sampling_seed}/{test['id']}".encode()
                adapter.seed = int.from_bytes(hashlib.sha256(key).digest()[:4], "big") % (2**31 - 1)
            return evaluate(test, adapter)
        copy = copies.get()
        try:
            return evaluate(test, make_adapter(args.model, args, copy))
        finally:
            copies.put(copy)

    with ThreadPoolExecutor(max_workers=max(1, args.workers)) as pool:
        futures = {pool.submit(one, t): t["id"] for t in tests}
        for done, fut in enumerate(as_completed(futures), 1):
            res = fut.result()
            results.append(res)
            if partial:
                with partial.open("a") as f:
                    f.write(json.dumps(res) + "\n")
            if not args.quiet:
                flag = "  ERROR" if res.get("error") else ""
                print(f"[{already + done}/{already + len(tests)}] {res['id']}  {res['score']:6.1f}{flag}", flush=True)

    results.sort(key=lambda r: r["id"])
    summary = summarize(results, by_id)
    if args.sampling_seed is not None:
        summary["sampling"] = {"seed": args.sampling_seed, "temperature": args.temperature}
    summary["seconds"] = round(time.time() - started, 1)
    if already:
        summary["resumed"] = True     # the time above covers only the last sitting
    text = report(summary, args.model, args.title or f"{args.tests} on {args.model}")

    if args.out:
        args.out.mkdir(parents=True, exist_ok=True)
        (args.out / "results.json").write_text(json.dumps(results, indent=1))
        (args.out / "summary.json").write_text(json.dumps(summary, indent=1))
        (args.out / "report.md").write_text(text)
        tdir = args.out / "transcripts"
        tdir.mkdir(exist_ok=True)
        for res in results:
            (tdir / f"{res['id']}.txt").write_text(res.get("transcript", ""))
        if partial and partial.exists():
            partial.unlink()

    print()
    print(f"{len(results)} tests, average score {summary['mean_test_score']}, "
          f"{summary['perfect_tests']} perfect, {len(summary['errors'])} errors, {summary['seconds']}s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
