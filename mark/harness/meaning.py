"""The meaning search behind the `find` tool.

`search` finds the exact text. When it finds nothing and Mark is looking something up, Mark calls `find` with a
short phrase in his own words, and `find` returns the lines whose meaning is closest to it:

    find what I pay each month for the flat
    ->  Lines close in meaning to "what I pay each month for the flat":
        home.md
        5: - Rent: £1,350 a month, due on day 5

Every non-empty line of every file is embedded together with where it sits: the file's title, and the heading or
the table's column row above it, so that "AF63 UMV" is known to be under "Car". The phrase is embedded the same
way, without any prefix. A line counts when its cosine similarity to the phrase is at least `CUTOFF`; the `TOP`
closest such lines are shown, grouped by file, the file with the closest line first, lines in file order. When no
line reaches the cutoff the answer is "Nothing close in meaning". Ties are broken by file name and line number,
so the answer depends only on the files and the phrase.

The model is IBM's Granite embedding model (English, 30M parameters, 384 dimensions, CLS pooling), at the pinned
revision below. The iPhone app runs the same model through Core ML (`iOSApp/Sources/Meaning.swift`).
"""

from __future__ import annotations

import hashlib
import math
import os
import threading
import re
from typing import Callable, Protocol, Sequence

MODEL = "ibm-granite/granite-embedding-30m-english"
REVISION = "9b5b096411652ec1189c68fcfb90d0a82c5b45af"
# Set on December 15, 2026 from 300 training scenarios OpenAI wrote, where the question's words are not the note's
# (corpus/out/granite-growth/meaning-651): at 0.66 the answer line is offered 90% of the time, and a near miss is
# offered 44% of the time when the answer is not there, so Mark must judge what is offered.
CUTOFF = float(os.environ.get("MARK_FIND_CUTOFF", "0.66"))
TOP = 5
MAX_TOKENS = 128

_BULLET = re.compile(r"^\s*(?:[-*•]\s+(?:\[[ xX]\]\s+)?|\d+[.)]\s+)")
_RULER = re.compile(r"^\s*\|?\s*:?-{2,}")


class Embedder(Protocol):
    def __call__(self, texts: Sequence[str]) -> list[list[float]]: ...


def _cells(line: str) -> list[str]:
    return [c.strip() for c in line.strip().strip("|").split("|")]


def passages(lines: Sequence[str], name: str) -> list[tuple[int, str]]:
    """(line number, the text embedded for it) for every non-empty line that is not a table ruler."""
    title = name[:-3] if name.endswith(".md") else name
    if lines and lines[0].startswith("# "):
        title = lines[0][2:].strip()
    heading, columns, out = "", "", []
    for i, raw in enumerate(lines, 1):
        line = raw.strip()
        if not line or _RULER.match(line):
            continue
        if line.startswith("#"):
            text = line.lstrip("#").strip()
            if i > 1:
                heading, columns = text, ""
            out.append((i, f"{title}. {text}" if i > 1 else text))
            continue
        if line.startswith("|") and line.endswith("|"):
            nxt = lines[i].strip() if i < len(lines) else ""
            if _RULER.match(nxt):                       # a row of column names
                columns = ", ".join(c for c in _cells(line) if c)
                out.append((i, f"{title}. {columns}"))
                continue
            content = ", ".join(c for c in _cells(line) if c)
            context = columns
        else:
            content = _BULLET.sub("", line)
            context = heading
        out.append((i, ". ".join(x for x in (title, context, content) if x)))
    return out


def cosine(a: Sequence[float], b: Sequence[float]) -> float:
    return sum(x * y for x, y in zip(a, b))


class Cache:
    """Embeddings by text, so that unchanged lines are not embedded again."""

    def __init__(self, embed: Embedder, size: int = 50_000):
        self.embed, self.size, self.store = embed, size, {}

    def __call__(self, texts: Sequence[str]) -> list[list[float]]:
        keys = [hashlib.sha256(t.encode()).hexdigest() for t in texts]
        todo = sorted({k: t for k, t in zip(keys, texts) if k not in self.store}.items())
        if todo:
            if len(self.store) + len(todo) > self.size:
                self.store.clear()
            for (k, _), v in zip(todo, self.embed([t for _, t in todo])):
                self.store[k] = v
        return [self.store[k] for k in keys]


def find_hits(files: dict[str, Sequence[str]], phrase: str, embed: Embedder, cutoff: float = None,
              top: int = TOP) -> list[tuple[str, int, float]]:
    """The closest lines at or above the cutoff: (file, line number, similarity), closest first."""
    cutoff = CUTOFF if cutoff is None else cutoff
    units = [(name, i, text) for name in sorted(files) for i, text in passages(files[name], name)]
    if not units or not phrase.strip():
        return []
    vectors = embed([phrase.strip()] + [t for _, _, t in units])
    q = vectors[0]
    scored = [(name, i, round(cosine(q, v), 6)) for (name, i, _), v in zip(units, vectors[1:])]
    scored = [s for s in scored if s[2] >= cutoff]
    scored.sort(key=lambda s: (-s[2], s[0], s[1]))
    return scored[:top]


# ---- the model ---------------------------------------------------------------------------------------------

_EMBEDDER: Embedder | None = None


def set_embedder(embed: Embedder | None) -> None:
    """Use another embedder, such as a stand-in in tests. None goes back to the Granite model."""
    global _EMBEDDER
    _EMBEDDER = Cache(embed) if embed else None


_LOADING = threading.Lock()


def embedder() -> Embedder | None:
    """The Granite model, loaded on first use, or None where it cannot be loaded."""
    global _EMBEDDER
    if _EMBEDDER is None and os.environ.get("MARK_FIND", "on") != "off":
        # Scoring runs tests in threads: two first calls at once must not both import transformers, whose lazy imports
        # then fail part-way and made find answer "not available" in some tests of rounds 11 and 11b.
        with _LOADING:
            if _EMBEDDER is None:
                try:
                    _EMBEDDER = Cache(_granite())
                except ImportError:
                    return None
    return _EMBEDDER


def _granite() -> Callable[[Sequence[str]], list[list[float]]]:
    import torch
    from transformers import AutoModel, AutoTokenizer
    tok = AutoTokenizer.from_pretrained(MODEL, revision=REVISION)
    model = AutoModel.from_pretrained(MODEL, revision=REVISION, torch_dtype=torch.float32).eval()

    def embed(texts: Sequence[str]) -> list[list[float]]:
        out = []
        with torch.inference_mode():
            for k in range(0, len(texts), 64):
                batch = tok(list(texts[k:k + 64]), padding=True, truncation=True, max_length=MAX_TOKENS,
                            return_tensors="pt")
                cls = model(**batch).last_hidden_state[:, 0]
                cls = torch.nn.functional.normalize(cls, dim=-1)
                out.extend(cls.tolist())
        return out
    return embed


def stand_in(texts: Sequence[str]) -> list[list[float]]:
    """A deterministic stand-in for tests: bag of words hashed into 64 dimensions, normalized."""
    out = []
    for t in texts:
        v = [0.0] * 64
        for w in re.findall(r"[a-z0-9]+", t.lower()):
            v[int(hashlib.md5(w.encode()).hexdigest(), 16) % 64] += 1.0
        n = math.sqrt(sum(x * x for x in v)) or 1.0
        out.append([x / n for x in v])
    return out
