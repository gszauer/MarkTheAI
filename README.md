# Mark Ex

113 regression tests cover failures observed while using Mark. The suite contains 157 steps and 1,174 checks. The fixtures use independently written messages and notebooks. Personal logs, original reports and replay transcripts are excluded.

A test starts with a notebook and a clock. Each message can have several main checks and guards. A guard earns credit only when a main check passes on that step. The final score is the mean of all test scores. See the [rules](rules.json), [grader](scoring.py) and [manifest](manifest.json).

## Check the runner

Use Python 3.11 or newer. These checks run without a model or credentials.

```sh
shasum -a 256 -c SHA256SUMS
MARK_FIND=off python3 run.py --model solution --quiet
MARK_FIND=off python3 run.py --model nothing --quiet
python3 test_field.py
```

All 113 reference solutions score 100. The no-action control scores zero.

## Run an evaluation

Install PyTorch and Transformers for [semantic lookup](mark/harness/meaning.py). Leave `MARK_FIND` enabled for a full run. Point the runner at an endpoint that serves Mark's native completion format.

```sh
python3 run.py --model mark:MODEL --base-url https://HOST/v1 \
  --key-file /path/to/key --max-tokens 4096 --out results/run
python3 run.py --model replay:results/run --out results/regraded
```

Use `--only mex-001` to run a single case.
