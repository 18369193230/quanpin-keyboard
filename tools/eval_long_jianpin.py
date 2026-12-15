#!/usr/bin/env python3
"""Long-jianpin (initials-string) eval + fitting set.

Why this exists: the quanpin fitting sets (tools/
eval_quanpin.py) had initials cases of length 1-5 only
(31 cases, max nssmn), so long initials strings -- a
whole sentence typed as initials, 6-12 letters -- were
never fitted or measured. Device evidence 2026-12-15
(cshyxchshj, grn, kshju) showed whole-string
compositions buried under partial words and variant
strings filling the head. Baseline on this set before
the long-jianpin batch: top5 1/280.

Construction (no invented words): sentence segments
from tools/eval/corpus_samples.jsonl (real corpus:
Tatoeba CC BY 2.0 FR / UD GSDSimp CC BY-SA 4.0 /
zhwiki CC BY-SA; see tools/eval/CORPUS.md), each
character mapped to the initial letter of its
highest-score dictionary reading (zh/ch/sh collapse
to z/c/s, the initials-column convention). Target is
the original segment; the input is its initials
string. Length = character count, strata 6-12.

Split: deterministic shuffle (seed 20261215), first
20 per stratum = fit half, next 20 = held-out test
half. Sweep parameters on fit, report test. Device
cases (cshyxchshj/changjianpin/grn/kshju) are NOT in
either half; they are signal checks only.

Usage: eval_long_jianpin.py [db] [--half fit|test|all]
Env params are eval_quanpin.py's QP_* knobs.
"""
import importlib.util
import json
import os
import random
import sqlite3
import sys
import time
from collections import defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load_engine(db_path):
    spec = importlib.util.spec_from_file_location(
        "eval_quanpin", os.path.join(ROOT, "tools",
                                     "eval_quanpin.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.QuanpinEngine(db_path)


def build_cases(db_path):
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    char_init = {}
    for word, pinyin in db.execute(
            "SELECT word, pinyin FROM entries "
            "WHERE length(word) = 1 AND pinyin IS NOT NULL "
            "AND pinyin != '' ORDER BY score DESC"):
        if word not in char_init:
            char_init[word] = pinyin.split()[0][0]
    rows = [json.loads(line) for line in open(os.path.join(
        ROOT, "tools", "eval", "corpus_samples.jsonl"))]
    cases = []
    for row in rows:
        text = row["expect"]
        if 6 <= len(text) <= 12 and all(
                c in char_init for c in text):
            buf = "".join(char_init[c] for c in text)
            cases.append((buf, text, row["source"]))
    random.Random(20261215).shuffle(cases)
    strata = defaultdict(list)
    for case in cases:
        strata[len(case[0])].append(case)
    fit, test = [], []
    for length in range(6, 13):
        fit += strata[length][:20]
        test += strata[length][20:40]
    return fit, test


def run(engine, cases, label):
    agg = defaultdict(lambda: [0, 0, 0, 0, 0])
    start = time.time()
    for buf, text, _source in cases:
        cands = engine.candidates(buf)
        rank = next((i for i, (w, _s, c) in enumerate(cands)
                     if w == text and c == len(buf)), 999)
        a = agg[len(buf)]
        a[0] += 1
        a[1] += rank == 0
        a[2] += rank < 3
        a[3] += rank < 5
        a[4] += rank < 16
    elapsed = time.time() - start
    tot = [0] * 5
    print(f"[{label}] n={len(cases)} "
          f"{elapsed:.1f}s ({elapsed / max(1, len(cases)) * 1000:.0f}ms/case)")
    for length in sorted(agg):
        a = agg[length]
        print(f"  len{length}: n={a[0]} top1={a[1]} "
              f"top3={a[2]} top5={a[3]} top16={a[4]}")
        for j in range(5):
            tot[j] += a[j]
    print(f"  TOTAL: n={tot[0]} top1={tot[1]} top3={tot[2]} "
          f"top5={tot[3]} top16={tot[4]}")
    return tot


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    half = "all"
    for a in sys.argv[1:]:
        if a.startswith("--half="):
            half = a.split("=", 1)[1]
    db_path = args[0] if args else os.path.join(
        ROOT, "Keyboard", "unified_dict.db")
    fit, test = build_cases(db_path)
    engine = load_engine(db_path)
    if half in ("fit", "all"):
        run(engine, fit, "fit")
    if half in ("test", "all"):
        run(engine, test, "test")


if __name__ == "__main__":
    main()
