#!/usr/bin/env python3
"""Per-prefix-position candidate-head quality curve.

Long-sentence typing is not one buffer class: every
letter position is a state the head must survive.
Samples corpus sentences (tools/eval/corpus_samples
.jsonl, Tatoeba/UD/zhwiki), types each in full pinyin
(per-character highest-score reading from the
dictionary, as in eval_audit), and at EVERY prefix
position measures whether the head still offers an
honest reading: a candidate whose text is a prefix of
the target sentence. Reported by absolute position
and by position-in-syllable (boundary / first letter
of a syllable / deeper inside a syllable), fit/test
split by sentence. Collapse positions are whole
classes to fix, not cases.

Usage: eval_prefix_curve.py [db] [--half fit|test|all]
       [--n sentences-per-half]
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


def load_module():
    spec = importlib.util.spec_from_file_location(
        "eval_quanpin", os.path.join(ROOT, "tools",
                                     "eval_quanpin.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def sentences(db_path, per_half):
    db = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    char_py = {}
    for word, pinyin in db.execute(
            "SELECT word, pinyin FROM entries "
            "WHERE length(word) = 1 AND pinyin IS NOT NULL "
            "AND pinyin != '' ORDER BY score DESC"):
        if word not in char_py:
            char_py[word] = pinyin.split()[0]
    corpus = [json.loads(line) for line in open(os.path.join(
        ROOT, "tools", "eval", "corpus_samples.jsonl"))]
    pool = [r["expect"] for r in corpus
            if len(r["expect"]) >= 8
            and all(c in char_py for c in r["expect"])]
    rng = random.Random(20261226)
    rng.shuffle(pool)
    out = []
    for text in pool[:per_half * 2]:
        syl = [char_py[c] for c in text]
        out.append((text, syl, "".join(syl)))
    return out[:per_half], out[per_half:]


def run(engine, sents, label):
    by_pos = defaultdict(lambda: [0, 0, 0, 0])
    by_kind = defaultdict(lambda: [0, 0, 0, 0])
    start = time.time()
    for text, syl, buf in sents:
        bounds = set()
        acc = 0
        for s in syl:
            acc += len(s)
            bounds.add(acc)
        for pos in range(1, min(len(buf), 36) + 1):
            cands = engine.candidates(buf[:pos])
            texts = [t for t, _s, _c in cands]
            assert len(texts) == len(set(texts)), \
                f"duplicate candidates {buf[:pos]}"
            honest = [bool(t) and text.startswith(t)
                      for t in texts]
            if pos in bounds:
                kind = "boundary"
            elif pos - 1 in bounds or pos == 1:
                kind = "syl-first-letter"
            else:
                kind = "syl-mid"
            for agg, key in ((by_pos, pos), (by_kind, kind)):
                a = agg[key]
                a[0] += 1
                a[1] += bool(honest[:1] and honest[0])
                a[2] += any(honest[:5])
                a[3] += any(honest[:16])
    print(f"[{label}] sentences={len(sents)} "
          f"{time.time() - start:.1f}s")
    print("  pos: n top1% top5% top16%")
    for pos in sorted(by_pos):
        a = by_pos[pos]
        print(f"  {pos:2d}: {a[0]:3d} "
              f"{100 * a[1] / a[0]:5.1f} "
              f"{100 * a[2] / a[0]:5.1f} "
              f"{100 * a[3] / a[0]:5.1f}")
    for kind in ("boundary", "syl-first-letter", "syl-mid"):
        a = by_kind[kind]
        if a[0]:
            print(f"  {kind}: n={a[0]} "
                  f"top1={100 * a[1] / a[0]:.1f}% "
                  f"top5={100 * a[2] / a[0]:.1f}% "
                  f"top16={100 * a[3] / a[0]:.1f}%")


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    half = "all"
    per_half = 60
    for a in sys.argv[1:]:
        if a.startswith("--half="):
            half = a.split("=", 1)[1]
        if a.startswith("--n="):
            per_half = int(a.split("=", 1)[1])
    db_path = args[0] if args else os.path.join(
        ROOT, "Keyboard", "unified_dict.db")
    module = load_module()
    engine = module.QuanpinEngine(db_path)
    if not hasattr(engine, "learning"):
        engine.learning = {}
    fit, test = sentences(db_path, per_half)
    if half in ("fit", "all"):
        run(engine, fit, "prefix-curve fit")
    if half in ("test", "all"):
        run(engine, test, "prefix-curve test")


if __name__ == "__main__":
    main()
