"""Select notebook lines for search. The caller handles excerpts and seen lines."""
import re

SKIP = frozenset("a an and are as at by do does for from how i in is it my of on or the to what which with".split())
WORDS = re.compile(r"[^\W_]+", re.UNICODE)


def term(word):
    if len(word) > 4 and word.endswith("ies"):
        return word[:-3] + "y"
    if len(word) > 3 and word.endswith("s") and not word.endswith(("ss", "us", "is")):
        return word[:-1]
    return word


def search_hits(files, query):
    """Keep literal searches first. Offer explicitly labelled word matches on a miss."""
    needle = query.lower()
    literal = [(name, i) for name, lines in files.items() for i, line in enumerate(lines, 1)
               if needle in line.lower()]
    plural = needle.isalpha() and term(needle) != needle
    if literal and not plural:
        return literal, False
    if not all(c.isalpha() or c.isspace() or c in "'’-" for c in needle):
        return literal, False
    if literal and any(needle in WORDS.findall(files[n][i-1].lower()) for n, i in literal):
        return literal, False
    words = WORDS.findall(needle)
    terms = {term(w) for w in words if len(w) > 1 and w not in SKIP}
    if not terms or len(words) == 1 and not plural:
        return literal, False
    # Rank by the most distinct query terms on a single source line. Never invent a snippet.
    best, related = 0, []
    for name, lines in files.items():
        for i, line in enumerate(lines, 1):
            score = len(terms.intersection(term(w) for w in WORDS.findall(line.lower())))
            if score > best:
                best, related = score, []
            if score and score == best:
                related.append((name, i))
    return (related, True) if related else (literal, False)
