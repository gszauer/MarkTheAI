# Brulion English

The Mark evaluation uses 701 English tasks from [janusz-bit’s Brulion benchmark](https://github.com/janusz-bit/brulion/tree/226302bd946e1896b80a1af7455e98198b45fc76/tests/assistantbench). Each task starts with a fresh notebook and a clock. Mark sees the file list and uses its usual tools. The grader checks the files, replies and tool trace. Divide the total number of passed tasks by 701. Each task has equal weight.

| Selection | Tasks | Fixtures |
| --- | ---: | --- |
| Handwritten and test | 125 | [34 handwritten and 91 generated](upstream/) |
| Development | 293 | [Ten notebooks](dev/upstream/) |
| Fresh | 283 | [Rebuilt in memory](fresh.py) from the pinned upstream dataset. Only totals are reported. |

The selection excludes tasks that depend on an open page, timed reminders, unsupported checkbox states and other behavior outside the notebook interface. The manifests record the selection and checksums. Keep all three selections out of training.

## Verify

Install Python 3.11 or newer, a C++20 compiler, pkg-config and Qt 6 Core development files. On Debian, the build dependencies are `g++ pkg-config qt6-base-dev`.

```sh
./prepare.sh
MARK_FIND=off python3 selftest.py
python3 fresh.py
```

The self-test checks 125 reference solutions and negative controls without model inference. The last command downloads two pinned source files and verifies the checksums of both derived selections. It prints only aggregate counts.

## Evaluate

Install PyTorch and Transformers for semantic lookup, leave `MARK_FIND` enabled and use a server that accepts Mark's native completion format.

```sh
python3 run.py --model MODEL --base-url https://HOST/v1 --key-file /path/to/key --out results/main
python3 run.py --model MODEL --base-url https://HOST/v1 --key-file /path/to/key --selection dev --out results/dev
python3 run.py --model MODEL --base-url https://HOST/v1 --key-file /path/to/key --fresh --out results/fresh
```

The first two summaries use `perfect` for the number passed. The Fresh summary uses `passed`. The adapter translates Mark calls to Brulion outcomes, so scores reflect this host and its tools. The grader ignores a claim detected only inside a clarifying question. It accepts two additional negative phrasings for the office Wi-Fi lookup.

## Attribution

The English notebooks and tasks are by janusz-bit (2026), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). This selection preserves rows from the [original dataset](https://huggingface.co/datasets/janusz-bit/brulion-assistant-tasks/tree/da89019a1d3a25b54cc6a3463d800c110450a08c/data). The upstream dataset card describes the full collection.

The [Qt grader](grader/) includes portions of the [original outcome checker](https://github.com/janusz-bit/brulion/blob/226302bd946e1896b80a1af7455e98198b45fc76/tests/assistantbench/bench.cpp) and a JSON-lines bridge for Mark. The bundled grader is licensed under [AGPL-3.0](grader/LICENSE).
