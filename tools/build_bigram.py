#!/usr/bin/env python3
"""Build a character-successor table from the rime-ice dictionary.

Source: rime-ice cn_dicts (GPL-3.0), the same lexicon the keyboard
imports. Not an independent corpus. For each 2-character dictionary
word AB, add weight 10**(score/1000) to A→B. Keep the top 20
successors per character. Stored score is int(log10(weight+1)*1000),
the same scale as a dictionary score.

Bonus formula used by tools/eval_rank.py (reproducible):
    if last word and next word are both single characters:
        bonus += min(table[last][next], cap)
    bonus is then clipped by the sentence cap (2000), same as
    collocation. cap is 250, 500 or 1000 in the reported runs.

This only fires on a single-character boundary, so it can pay for
splitting a 2-character dictionary word. That is why it has to clear
diyigekw still starting with 第一 before it may be wired in.
"""
import json
import math
import sqlite3
import sys
from collections import defaultdict


def build(db_path, out_path, topn=20):
    db = sqlite3.connect(db_path)
    counts = defaultdict(lambda: defaultdict(float))
    for word, score in db.execute(
            "SELECT word, MAX(score) FROM entries GROUP BY word"):
        if len(word) != 2:
            continue
        counts[word[0]][word[1]] += 10 ** (score / 1000)
    table = {}
    pairs = 0
    for prev, nxts in counts.items():
        top = sorted(nxts.items(), key=lambda kv: -kv[1])[:topn]
        table[prev] = {n: int(math.log10(c + 1) * 1000) for n, c in top}
        pairs += len(top)
    json.dump(table, open(out_path, "w"), ensure_ascii=False)
    print(f"characters={len(table)} pairs={pairs} bytes={__import__('os').path.getsize(out_path)} -> {out_path}")


if __name__ == "__main__":
    build(sys.argv[1], sys.argv[2])
