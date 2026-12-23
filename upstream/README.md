---
license: cc-by-4.0
pretty_name: Brulion assistant tasks
language:
- pl
- en
multilinguality: multilingual
size_categories:
- 1K<n<10K
task_categories:
- text-generation
tags:
- tool-calling
- function-calling
- agent
- benchmark
- synthetic
- notes
- markdown
- brulion
configs:
- config_name: tasks
  default: true
  data_files:
  - split: hand
    path: data/tasks-hand.jsonl
  - split: test
    path: data/tasks-test.jsonl
  - split: sft
    path: data/tasks-sft.jsonl
  - split: grpo
    path: data/tasks-grpo.jsonl
- config_name: notebooks
  data_files:
  - split: hand
    path: data/notebooks-hand.jsonl
  - split: test
    path: data/notebooks-test.jsonl
  - split: sft
    path: data/notebooks-sft.jsonl
  - split: grpo
    path: data/notebooks-grpo.jsonl
- config_name: training
  data_files:
  - split: train
    path: training/*.jsonl
---

# Brulion assistant tasks

Tasks for the assistant of [Brulion](https://github.com/janusz-bit/brulion), an offline-first Markdown notes app: made-up
notebooks — folders of Markdown notes with a daily journal, tasks, due dates, reminders, links and
tags — and requests about them whose outcome is known. `brulion-assistantbench` runs the app's
real assistant on a copy of a task's notebook and checks what came of it: the notes afterwards,
the answer's facts, the tools called. They are what
[janusz-bit/brulion-assistant-1.7b](https://huggingface.co/janusz-bit/brulion-assistant-1.7b) was trained and measured on.

Everything here is made up: no real notes, conversations or people. Names, phone numbers,
addresses and codes are invented; any likeness to real ones is chance.

## Splits

| Split | Use | Notebooks | Tasks | Polish | English | Seeds |
|---|---|---|---|---|---|---|
| `hand` | written by hand; measuring only | 4 | 88 | 45 | 43 | – |
| `test` | generated; measuring only | 6 | 245 | 124 | 121 | 1001–1003 |
| `sft` | generated; supervised fine-tuning | 72 | 3 465 | 1 735 | 1 730 | 1–12, 25–48 |
| `grpo` | generated; GRPO | 48 | 2 290 | 1 142 | 1 148 | 73–96 |

* `hand` — written by hand (`finetune/notebooks`, `finetune/tasks` of the repository), for
  measuring only: training never saw them, nor their notebooks.
* `test` — generated, for measuring only: other seeds (other notebooks and facts) than training,
  and of each task's ways of asking the last one, which training never saw.
* `sft` — generated, the tasks supervised fine-tuning learnt from (below, "Training sequences");
  5 % of them, chosen by their id, were held out for a validation loss.
* `grpo` — generated, the tasks whose solutions' steps were GRPO's prompts.

Tasks by category:

| Category | `hand` | `test` | `sft` | `grpo` |
|---|---|---|---|---|
| `search` | 20 | 64 | 968 | 643 |
| `query` | 14 | 24 | 288 | 192 |
| `read` | 4 | 23 | 333 | 217 |
| `append` | 8 | 28 | 399 | 259 |
| `journal` | 8 | 18 | 216 | 144 |
| `update` | 9 | 34 | 530 | 353 |
| `write` | 4 | 6 | 72 | 48 |
| `multi` | 8 | 18 | 227 | 146 |
| `no_tool` | 5 | 18 | 216 | 144 |
| `clarify` | 4 | 6 | 144 | 96 |
| `decline` | 4 | 6 | 72 | 48 |

## Layout

```text
<split>/notebooks/<notebook>/…   a notebook's Markdown files, as the app's notebook folder holds them
<split>/tasks/<notebook>.json     the tasks on that notebook, in the bench's format
data/tasks-<split>.jsonl          the same tasks, one per line (for the viewer and `datasets`)
data/notebooks-<split>.jsonl      the notebooks' files, one per line: notebook, path, language, text
training/*.jsonl                  the training sequences, as the bench wrote them
```

```python
from datasets import load_dataset
tasks = load_dataset("janusz-bit/brulion-assistant-tasks", "tasks", split="test")
notebooks = load_dataset("janusz-bit/brulion-assistant-tasks", "notebooks", split="test")
```

## A task

A task file holds the tasks of one notebook; `notebook`, `language` and `now` (the clock, local
wall-clock time) are shared by its tasks, each may give its own:

```json
{
  "notebook": "dom-pl",
  "language": "pl",
  "now": "2026-11-16T09:30",
  "tasks": [
    {
      "id": "dom-pl/opony-zrobione",
      "category": "update",
      "ask": "Opony już wymienione, odhacz to.",
      "expect": {
        "files": [
          {
            "path": "Samochód.md",
            "matches": [
              "- \\[x\\] Wymienić opony na zimowe"
            ],
            "contains": [
              "#auto",
              "📅 2026-11-22"
            ]
          }
        ]
      },
      "solution": [
        {
          "call": "search_notes",
          "input": {
            "query": "opony"
          }
        },
        {
          "call": "update_block",
          "input": {
            "ref": "{{ref Samochód.md#L6}}",
            "text": "Wymienić opony na zimowe 📅 2026-11-22 #auto",
            "status": "done"
          }
        },
        {
          "answer": "Odhaczyłam wymianę opon na zimowe w [[Samochód]]."
        }
      ]
    }
  ]
}
```

| Key | Meaning |
|---|---|
| `id` | unique: `<notebook>/<name>` |
| `category` | `search`, `query`, `read`, `append`, `journal`, `update`, `write`, `multi` (several steps or a sum), `no_tool` (no tool needed), `clarify` (the assistant must ask back), `decline` (the user says no to a change) |
| `ask` / `messages` | the user's message, or a conversation (`{role, content}`, the user's last) |
| `page` | the page the conversation is about (its text goes along, as when the chat is opened from a page) |
| `answers` | the user's answers to the changes asked for, in order: `yes`, `all`, `no` |
| `expect.files` | notes that must exist afterwards, each with text checks; `path` may be a list (one of them must pass) |
| `expect.onlyListedChanges` | no other note may be created, changed or removed (default `true`) |
| `expect.answer` | text checks of the assistant's answer |
| `expect.toolsCalled`, `toolsNotCalled`, `noTools` | tools that must, must not be called; no tool at all |
| `solution` | one way of doing it, as the model's turns: `{"call": name, "input": {…}}`, `{"calls": […]}` or `{"answer": "…"}` (last), each with `thoughts` if wanted; a call with `unlessShown` is made only when no tool result before shows that text; `alternatives` names other calls as right at that step (a retry) |
| `note` | why the task is as it is |

Text checks compare words with letter case and diacritics folded ("Żółw" holds "zolw"):
`contains` (every one), `anyOf` (of each group at least one), `notContains` (none), `matches`
(every one matches) and `notMatches` (none matches) — regular expressions over the text as
written, case-insensitive, `^` and `$` at every line. Whatever the task, a note that gets the same
line twice fails, and so does an answer that claims a change no call made. A solution's
`{{ref Page.md#L6}}` is the block's ref as a search of the conversation gave it. In
`data/tasks-*.jsonl`, `expect` and `solution` are JSON texts (their shapes vary from task to
task), the rest plain columns.

## Running the tasks

```sh
git clone https://github.com/janusz-bit/brulion brulion && cd brulion
hf download janusz-bit/brulion-assistant-tasks --repo-type dataset --exclude "training/*" --local-dir tasks
nix develop -c scripts/dev-build.sh brulion-assistantbench
build/tests/assistantbench/brulion-assistantbench --solution \
    --tasks tasks/test/tasks --notebooks tasks/test/notebooks          # every task done by its own solution
```

The model, on a GPU through llama.cpp's server (16 384 tokens of context a slot, control tokens
written as text), without thinking (`--effort low`):

```sh
llama-server -m LFM3-1.7B-QAD-Q4_0.gguf --lora brulion-assistant-1.7b-lora.gguf -c 65536 -np 4 -ngl 99 \
    --special --no-context-shift --port 8091
build/tests/assistantbench/brulion-assistantbench --server http://127.0.0.1:8091 \
    --model LFM3-1.7B-QAD-Q4_0.gguf --effort low --jobs 4 \
    --tasks tasks/test/tasks --notebooks tasks/test/notebooks --out results.jsonl
```

docs/FINETUNE.md in the repository describes the bench, the task format, the runs and the
training. The generated splits come from `finetune/generate.py` (Python, the standard library
only). A notebook is named `gen-<split>-<language>-<seed>`; `--count N --seed S` makes the
notebooks of seeds S to S + N/2 − 1, a Polish and an English one each, and the same seed makes the
same notebook:

```sh
python3 -I finetune/generate.py --out test --split test --count 6 --seed 1001
```

The splits here, made again by the generator of the commit below:

* `test`: `--split test --count 6 --seed 1001` — the same files.
* `sft`: `--split train --count 24 --seed 1` and `--split train --count 48 --seed 25` — the same notebooks, tasks and solutions; for 263 of the 3 465 tasks the generator writes later checks (`expect`). The files here are the ones training used.
* `grpo`: `--split train --count 48 --seed 73` — the same notebooks, tasks and solutions; for 186 of the 2 290 tasks the generator writes later checks (`expect`). The files here are the ones training used.

## Results

Measured 2026-11-18 with the bench's llama-server runner (llama.cpp on a GPU), every model over `LFM3-1.7B-QAD-Q4_0.gguf` (the fine-tuned ones with their adapter added by `--lora`): the app's prompt and sampling (temperature 0.1, top-k 50, repetition penalty 1.1 over 64 tokens), 16 384 tokens of context, at most 2 048 tokens per answer. Brulion Assistant 1.7B and SFT stage alone (rank 16) ran every task four times (seeds 2986414103–2986414106: the app's and the next three); the others once (seed 2986414103). Where a model ran several times, its cells are a run's mean. Requests, failed tool calls and tokens written are of the test set.

| Model | Runs | 88 hand-written | 245 generated (test) | Polish (test, 124) | English (test, 121) | Requests per task | Failed tool calls per run | Tokens written per task |
|---|---|---|---|---|---|---|---|---|
| **Brulion Assistant 1.7B** | 4 | 74.25 (84.4 %) | 232.25 (94.8 %) | 113.75 | 118.5 | 2.1 | 0 | 57 |
| SFT stage alone (rank 16) | 4 | 74.5 (84.7 %) | 228.5 (93.3 %) | 110.75 | 117.75 | 2.3 | 2 | 67 |
| LFM3-1.7B, thinking | 1 | 74 (84.1 %) | 218 (89.0 %) | 103 | 115 | 4.3 | 19 | 1310 |
| LFM3-1.7B, no thinking | 1 | 54 (61.4 %) | 174 (71.0 %) | 80 | 94 | 4.9 | 108 | 187 |

Brulion Assistant 1.7B, its 4 runs: 232, 233, 231, 233 of the 245 generated; 75, 74, 76, 72 of the 88 hand-written. SFT stage alone (rank 16), its 4 runs: 227, 228, 229, 230 of the 245 generated; 75, 75, 75, 73 of the 88 hand-written. Runs of the same model differ by up to four of the hand-written tasks (72 to 76 in four runs), so the two fine-tuned models ran four times. Run for run (the same seeds), GRPO's stage did 5, 5, 2 and 3 more of the generated tasks than the SFT stage alone (3.75 on average; 12 of the 15 Polish ones) and none more of the hand-written.

## Training sequences

`training/*.jsonl` are the bench's `--training` lines the model was trained on, in the order the
bench wrote them: per line a task's `id`, `category`, `language`, `model`, `attempt`, `seed`,
`temperature`, `sequence` (its number within the attempt) and `segments` — the sequence as the
model read and wrote it, each segment `{text, special, train, tokens}`: a control token or a text,
whether it is learnt, its tokens in LFM3's vocabulary (llama.cpp's, of the prompts the app wrote).
`model` says how a sequence was made:

* `solution` — the task's solution written as the model's turns, every step learnt;
* `guided` — the solution's calls, then the base model's own answer (LiquidAI/LFM3-1.7B, Liquid
  AI's QAD 4-bit file, without thinking), sampled; kept when the task passed;
* `corrected` — an earlier fine-tune of this project (SFT 1 + GRPO 1 in docs/FINETUNE.md) took
  the first one or two steps itself, read but not learnt, and the solution went on from where they
  led, learnt; kept when the task passed.

| File | Kind (`model`) | Tasks of | Tasks | Sequences | Attempts, temperature | Learnt in | Size |
|---|---|---|---|---|---|---|---|
| `training/taught-training.jsonl` | `solution` | `sft` (seeds 1–12) | 1 156 | 1 156 | – | SFT | 33.0 MB |
| `training/guided-training.jsonl` | `guided` | `sft` (seeds 1–12) | 1 005 | 3 009 | 4 at 0.8 | SFT | 87.7 MB |
| `training/taught2-training.jsonl` | `solution` | `sft` (seeds 25–48) | 2 308 | 2 308 | – | SFT | 65.8 MB |
| `training/corrected1-training.jsonl` | `corrected` | `sft` (seeds 25–48) | 2 048 | 2 574 | 2 at 0.8 | SFT | 76.0 MB |
| `training/corrected2-training.jsonl` | `corrected` | `sft` (seeds 25–48) | 470 | 637 | 2 at 0.8 | SFT | 20.7 MB |
| `training/taught3-training.jsonl` | `solution` | `grpo` (seeds 73–96) | 2 290 | 2 290 | – | GRPO (prompts) | 65.3 MB |

Supervised fine-tuning learnt the `train` segments of each task's best two attempts (no failed
tool call first, then the fewest tokens written) — not an answer whose tool call failed, nor the
tasks held out for its validation loss. GRPO learnt none of them: it took their steps as prompts
and wrote answers of its own.

## License

The notebooks, the tasks and the training sequences: CC BY 4.0, by janusz-bit
(2026). The training sequences hold text written by models too — the base model's
answers (`guided`) and the earlier fine-tune's steps (`corrected`), both from LiquidAI/LFM3-1.7B
under the LFM Open License v1.0, which has no terms for a model's output — and token ids of its
vocabulary. Their prompts hold the app's system text and tool descriptions, which the app's
repository has under AGPL-3.0; here they are under CC BY 4.0 as well. The
generator, the bench and the app are AGPL-3.0 code in [the app's repository](https://github.com/janusz-bit/brulion). The cards
describe commit [`226302bd94`](https://github.com/janusz-bit/brulion/tree/226302bd946e1896b80a1af7455e98198b45fc76).
