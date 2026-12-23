# Mark 500

550 conversations test how a model manages a Markdown notebook. Each JSON file contains the starting notes, a clock, messages, reference operations and checks. The original case identifiers run from `m300-001` through `m300-550`.

The first 400 conversations cover ordinary notebook operations, scope, missing information and follow-up requests. The remaining 150 cover semantic lookups, units and Markdown edits. Report one mean across all 550 cases. A case can earn partial credit. The [scorer](mark/evalkit/checks.py) checks the tool calls, replies, edits and surrounding content.

## Verify the fixtures

Use Python 3.11 or newer. These commands use scripted responses. They require no API key or model.

```sh
shasum -a 256 -c SHA256SUMS
MARK_FIND=off python3 -m mark.evalkit.run --model solution --quiet
MARK_FIND=off python3 -m mark.evalkit.run --model nothing --quiet
```

All 550 reference solutions score 100. The no-action control scores 1.6 on average. Some cases expect no change.

## Evaluate a model

For a full evaluation, install PyTorch and Transformers for [semantic lookup](mark/harness/meaning.py) and leave `MARK_FIND` enabled. The harness loads a pinned Granite embedding model. Use an endpoint that accepts Mark's native completion format.

```sh
python3 -m mark.evalkit.run --model mark:MODEL --base-url https://HOST/v1 \
  --key-file /path/to/key --max-tokens 4096 --temperature 0 --out results/run
```

Use `--only m300-001` to inspect a single case. The runner also supports saved transcripts, OpenAI and Anthropic adapters. The Anthropic adapter needs the `anthropic` Python package. For comparisons using a tool description set `MARK_EDITION=2`. The native Mark release starts with the file list.
